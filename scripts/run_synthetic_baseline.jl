#!/usr/bin/env julia
using Dates, Downloads, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","SyntheticDiagnostics.jl"))
using .ExtractionContract, .SyntheticDiagnostics
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/run_synthetic_baseline.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(ARGS[1])
const CONFIG_PATH=joinpath(REPO,length(ARGS)==2 ? ARGS[2] : "config/diagnostics/gemma-synthetic-v1.toml")
const PLAN=TOML.parsefile(CONFIG_PATH)
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
const MODEL=CONTRACT.config["model_comparison"]["first_model_alias"]
const DIRECTORY=joinpath(ROOT,PLAN["output_directory"],Dates.format(now(UTC),"yyyymmddTHHMMSS"))
mkpath(DIRECTORY)
const DOWNLOADER=Downloads.Downloader()
DOWNLOADER.easy_hook=(easy,info)->Downloads.Curl.setopt(easy,Downloads.Curl.CURLOPT_LOW_SPEED_TIME,POLICY["http_low_speed_timeout_seconds"])
digest(path)=bytes2hex(open(sha256,path))
canonical(name)=occursin(':',last(split(name,'/'))) ? name : name*":latest"

function save_json(relative,value)
    path=joinpath(DIRECTORY,relative*".json")
    mkpath(dirname(path))
    open(io->JSON3.pretty(io,value),path,"w")
end
function api(path,relative;payload=nothing)
    isnothing(payload) || save_json(relative*"-request",payload)
    output=IOBuffer()
    response=Downloads.request(PLAN["native_base_url"]*path;
        method=isnothing(payload) ? "GET" : "POST",headers=["Content-Type"=>"application/json"],
        input=isnothing(payload) ? nothing : IOBuffer(JSON3.write(payload)),output,
        timeout=POLICY["timeout_seconds"],downloader=DOWNLOADER,throw=false)
    raw=String(take!(output))
    response_path=joinpath(DIRECTORY,relative*"-response.json")
    mkpath(dirname(response_path)); write(response_path,raw)
    response isa Downloads.RequestError && throw(response)
    response.status==200 || error("HTTP $(response.status): $raw")
    value=JSON3.read(raw,Dict{String,Any})
    haskey(value,"error") && error(string(value["error"]))
    value
end
const GPU_SAMPLES=Dict{String,Any}[]
function sample_gpu()
    raw=read(`nvidia-smi --query-gpu=index,memory.used,memory.free,utilization.gpu --format=csv,noheader,nounits`,String)
    devices=isempty(strip(raw)) ? Any[] : [Dict("index"=>parse(Int,f[1]),"used_mib"=>parse(Int,f[2]),"free_mib"=>parse(Int,f[3]),"utilization_percent"=>parse(Int,f[4])) for f in (strip.(split(line,',')) for line in split(strip(raw),'\n'))]
    sample=Dict{String,Any}("at_utc"=>string(now(UTC)),"gpus"=>devices)
    push!(GPU_SAMPLES,sample)
    open(joinpath(DIRECTORY,"gpu-telemetry.jsonl"),"a") do io
        println(io,JSON3.write(sample))
    end
    sample
end
gpu_ids(sample)=Set(device["index"] for device in sample["gpus"])

function diagnose_case(example,response,elapsed,running)
    choice=only(response["choices"])
    message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not a JSON object"] : validate_output(CONTRACT,output,String(example["text"]))
    comparison=isempty(issues) ? compare_fixture(example["expected"],output) : Dict{String,Any}()
    loaded=only(filter(model->canonical(model["name"])==canonical(MODEL),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    runtime_checks=Dict("finished_normally"=>choice["finish_reason"]=="stop",
        "thinking_disabled"=>all(value->isnothing(value)||isempty(value),reasoning),
        "effective_context_matches"=>loaded["context_length"]==POLICY["planned_context_tokens"],
        "fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "reported_input_and_output_budget_fit"=>response["usage"]["prompt_tokens"]+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=loaded["context_length"])
    status = !all(values(runtime_checks)) ? "runtime_protocol_issue" :
             !isempty(issues) ? "structural_or_evidence_issue" :
             !comparison["values_agree"] ? "fixture_difference_review" :
             !comparison["evidence_strings_agree"] ? "fixture_values_agree_evidence_review" : "matches_fixture"
    Dict("case_id"=>String(example["id"]),"in_prompt"=>String(example["id"]) in CONTRACT.config["prompt_example_ids"],
        "attempted"=>true,"status"=>status,"structurally_admissible"=>isempty(issues),
        "validation_issues"=>issues,"fixture_comparison"=>comparison,"runtime_checks"=>runtime_checks,
        "wall_seconds"=>elapsed,"usage"=>response["usage"],"finish_reason"=>choice["finish_reason"],
        "running_model"=>loaded)
end

function main()
    started=now(UTC)
    snapshot=joinpath(DIRECTORY,"configuration")
    mkpath(snapshot)
    for (source,name) in ((CONFIG_PATH,"run-config.toml"),((@__FILE__),"run_synthetic_baseline.jl"),
                          (joinpath(REPO,"src/SyntheticDiagnostics.jl"),"SyntheticDiagnostics.jl"),
                          (joinpath(REPO,PLAN["baseline_manifest"]),"baseline-lock.toml"))
        cp(source,joinpath(snapshot,name))
    end
    # All requests are fixed and saved before observing the first response.
    for example in CONTRACT.examples
        prefix="cases/"*String(example["id"])
        save_json(prefix*"/request",render_request(CONTRACT,String(example["text"])))
        save_json(prefix*"/expected-fixture",example["expected"])
    end
    results=Dict{String,Any}[]
    failures=String[]
    initial=sample_gpu()
    length(initial["gpus"])==PLAN["required_gpu_count"] || error("Expected both GPUs before any inference")
    api("/api/version","server-version")
    tags=api("/api/tags","installed-models")
    model=only(filter(model->canonical(model["name"])==canonical(MODEL),tags["models"]))
    model["digest"]==CONTRACT.config["model_pins"]["gemma_alias_digest"] || error("Installed Gemma alias digest differs from the frozen pin")
    api("/api/show","model-show";payload=Dict("model"=>MODEL))
    monitoring=Ref(true)
    healthy=Ref(true)
    monitor=@async while monitoring[]
        try
            healthy[] &= gpu_ids(sample_gpu())==gpu_ids(initial)
        catch error
            healthy[]=false
            push!(failures,"GPU telemetry: "*sprint(showerror,error))
        end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    try
        for (index,example) in enumerate(CONTRACT.examples)
            healthy[] || break
            id=String(example["id"])
            prefix="cases/"*id
            println("Case $index/$(length(CONTRACT.examples)): $id")
            flush(stdout)
            t=time()
            try
                response=api("/v1/chat/completions",prefix*"/provider";payload=render_request(CONTRACT,String(example["text"])))
                running=api("/api/ps",prefix*"/running")
                result=diagnose_case(example,response,time()-t,running)
                save_json(prefix*"/diagnostic",result)
                push!(results,result)
                println("  $(result["status"]); $(result["usage"]["prompt_tokens"]) input tokens, $(result["usage"]["completion_tokens"]) output tokens")
                flush(stdout)
                if !all(values(result["runtime_checks"]))
                    push!(failures,"$id: runtime protocol mismatch")
                    break
                end
                healthy[] &= gpu_ids(sample_gpu())==gpu_ids(initial)
            catch error
                detail=sprint(showerror,error)
                result=Dict{String,Any}("case_id"=>id,"in_prompt"=>id in CONTRACT.config["prompt_example_ids"],
                    "attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-t)
                push!(results,result); save_json(prefix*"/diagnostic",result)
                push!(failures,"$id: $detail")
                println("Stopped: $detail"); flush(stdout)
                break
            end
        end
    finally
        monitoring[]=false
        wait(monitor)
    end
    for example in CONTRACT.examples
        id=String(example["id"])
        any(result->result["case_id"]==id,results) && continue
        push!(results,Dict("case_id"=>id,"in_prompt"=>id in CONTRACT.config["prompt_example_ids"],"attempted"=>false,"status"=>"not_attempted_after_stop"))
    end
    try
        api("/api/generate","unload";payload=Dict("model"=>MODEL,"keep_alive"=>0))
    catch error
        push!(failures,"Unload: "*sprint(showerror,error))
    end
    final_gpu=try sample_gpu() catch; Dict{String,Any}("gpus"=>Any[]) end
    if gpu_ids(final_gpu)!=gpu_ids(initial)
        push!(failures,"GPU inventory changed during the diagnostic run")
    end
    if !isempty(failures)
        since=Dates.format(started,"yyyy-mm-dd HH:MM:SS")*" UTC"
        for (name,arguments) in (("ollama-runtime.log",["-u","ollama"]),("kernel-gpu.log",["-k"]))
            try
                write(joinpath(DIRECTORY,name),read(Cmd(["journalctl","-b","--since="*since,"--no-pager",arguments...]),String))
            catch error
                write(joinpath(DIRECTORY,name),sprint(showerror,error))
            end
        end
    end
    save_json("case-results",results)
    groups=Dict{String,Any}[]
    for (label,in_prompt) in (("examples_in_protocol",true),("other_synthetic_cases",false))
        rows=filter(result->result["in_prompt"]==in_prompt,results)
        comparable=filter(result->haskey(result,"fixture_comparison")&&!isempty(result["fixture_comparison"]),rows)
        fields=Dict(field=>Dict("comparable_cases"=>length(comparable),
            "cases_with_expected_claim"=>count(row->row["fixture_comparison"]["fields"][field]["expected_claims"]>0,comparable),
            "value_agreement_cases"=>count(row->row["fixture_comparison"]["fields"][field]["values_agree"],comparable))
            for field in ("deaths","injuries","damage_direct","loss_indirect","ambiguities","place_date"))
        push!(groups,Dict("group"=>label,"cases"=>length(rows),"attempted"=>count(row->row["attempted"],rows),
            "status_counts"=>Dict(status=>count(row->row["status"]==status,rows) for status in unique(row["status"] for row in rows)),"fields"=>fields))
    end
    artifacts=[Dict("path"=>relpath(joinpath(directory,name),ROOT),"bytes"=>filesize(joinpath(directory,name)),"sha256"=>digest(joinpath(directory,name))) for (directory,_,names) in walkdir(DIRECTORY) for name in sort(names)]
    report=Dict("version"=>PLAN["version"],"started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),
        "status"=>isempty(failures) ? "completed" : "stopped_runtime_failure",
        "scope"=>PLAN["scope"],"baseline_id"=>CONTRACT.config["version"],"prompt_version"=>CONTRACT.config["prompt_version"],
        "baseline_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_manifest"])),"contract"=>contract_fingerprint(CONTRACT),
        "run_config_sha256"=>digest(CONFIG_PATH),"runner_sha256"=>digest(@__FILE__),
        "comparison_code_sha256"=>digest(joinpath(REPO,"src/SyntheticDiagnostics.jl")),"model"=>model,
        "synthetic_model_calls"=>count(row->row["attempted"],results),"corpus_documents_read"=>0,"corpus_model_calls"=>0,
        "case_results"=>results,"groups"=>groups,"errors"=>failures,"gpu_inventory_intact"=>gpu_ids(final_gpu)==gpu_ids(initial),
        "long_input_test_run"=>false,"artifacts"=>artifacts,
        "limitation"=>"Synthetic fixture representation agreement is not article extraction accuracy. Evidence support and alternative representations need review; no NOAA reference comparison was performed.")
    open(io->TOML.print(io,report;sorted=true),joinpath(DIRECTORY,"summary.toml"),"w")
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println(JSON3.write(groups))
    println("Run status: $(report["status"]); saved $(PLAN["manifest_path"])")
end

main()
