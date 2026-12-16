#!/usr/bin/env julia
using Dates, Downloads, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract
const REPEAT="--repeat" in ARGS
const POSITIONAL=filter(!=("--repeat"),ARGS)
length(POSITIONAL) in (1,2) || error("Usage: julia --project=. scripts/run_development_pilot.jl DATA_ROOT [CONFIG] [--repeat]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(first(POSITIONAL))
const CONFIG=length(POSITIONAL)==2 ? POSITIONAL[2] : "config/diagnostics/development-pilot-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const PREVIOUS_MANIFEST=joinpath(REPO,PLAN["manifest_path"])
isfile(PREVIOUS_MANIFEST) && !REPEAT && error("This diagnostic already has a run manifest. Use --repeat explicitly for a controlled repeat of the fixed cohort; the previous index will be archived and no prior outputs overwritten.")
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
const MODEL=CONTRACT.config["model_comparison"]["first_model_alias"]
digest(path)=bytes2hex(open(sha256,path))
canonical(name)=occursin(':',last(split(name,'/'))) ? name : name*":latest"
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
const COHORT=TOML.parsefile(joinpath(REPO,PLAN["selection_manifest"]))
COHORT["config_sha256"]==digest(joinpath(REPO,CONFIG)) || error("Selection configuration changed")
for file in COHORT["artifacts"]
    path=joinpath(ROOT,file["path"])
    filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Fixed cohort changed")
end
const INPUTS=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"inputs.jsonl"))
const SIDECARS=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"sidecars.jsonl"))
getindex.(INPUTS,"document_id")==getindex.(COHORT["selected_documents"],"document_id") || error("Fixed cohort order changed")
const DIRECTORY=joinpath(ROOT,PLAN["output_directory"],Dates.format(now(UTC),"yyyymmddTHHMMSS"))
mkpath(DIRECTORY)
const DOWNLOADER=Downloads.Downloader()
DOWNLOADER.easy_hook=(easy,info)->Downloads.Curl.setopt(easy,Downloads.Curl.CURLOPT_LOW_SPEED_TIME,POLICY["http_low_speed_timeout_seconds"])
function save_json(relative,value)
    path=joinpath(DIRECTORY,relative*".json"); mkpath(dirname(path))
    open(io->JSON3.pretty(io,value),path,"w")
end
function api(path,relative;payload=nothing)
    isnothing(payload) || save_json(relative*"-request",payload)
    output=IOBuffer()
    response=Downloads.request(PLAN["native_base_url"]*path;method=isnothing(payload) ? "GET" : "POST",
        headers=["Content-Type"=>"application/json"],input=isnothing(payload) ? nothing : IOBuffer(JSON3.write(payload)),
        output,timeout=POLICY["timeout_seconds"],downloader=DOWNLOADER,throw=false)
    raw=String(take!(output)); path=joinpath(DIRECTORY,relative*"-response.json"); mkpath(dirname(path)); write(path,raw)
    response isa Downloads.RequestError && throw(response)
    response.status==200 || error("HTTP $(response.status): $raw")
    result=JSON3.read(raw,Dict{String,Any})
    haskey(result,"error") && error(string(result["error"]))
    result
end
function sample_gpu()
    raw=read(`nvidia-smi --query-gpu=index,memory.used,memory.free,utilization.gpu --format=csv,noheader,nounits`,String)
    devices=isempty(strip(raw)) ? Any[] : [Dict("index"=>parse(Int,f[1]),"used_mib"=>parse(Int,f[2]),"free_mib"=>parse(Int,f[3]),"utilization_percent"=>parse(Int,f[4])) for f in (strip.(split(line,',')) for line in split(strip(raw),'\n'))]
    sample=Dict("at_utc"=>string(now(UTC)),"gpus"=>devices)
    open(io->println(io,JSON3.write(sample)),joinpath(DIRECTORY,"gpu-telemetry.jsonl"),"a")
    sample
end
gpu_ids(sample)=Set(gpu["index"] for gpu in sample["gpus"])
function diagnose(input,sidecar,response,elapsed,running)
    choice=only(response["choices"]); message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response is not a JSON object"] : validate_output(CONTRACT,output,input["text"])
    loaded=only(filter(model->canonical(model["name"])==canonical(MODEL),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    delta=response["usage"]["prompt_tokens"]-sidecar["input_tokens"]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop",
        "thinking_disabled"=>all(value->isnothing(value)||isempty(value),reasoning),
        "effective_context_matches"=>loaded["context_length"]==POLICY["planned_context_tokens"],
        "fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "token_counts_consistent"=>abs(delta)<=PLAN["maximum_token_count_delta"],
        "reported_input_and_output_budget_fit"=>response["usage"]["prompt_tokens"]+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=loaded["context_length"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible_needs_reference_comparison" : "structural_or_evidence_issue"
    Dict("document_id"=>input["document_id"],"genre"=>input["genre"],"attempted"=>true,"status"=>status,
        "validation_issues"=>issues,"runtime_checks"=>checks,"wall_seconds"=>elapsed,"usage"=>response["usage"],
        "offline_input_tokens"=>sidecar["input_tokens"],"native_minus_offline_tokens"=>delta,
        "record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"]),"running_model"=>loaded)
end
function main()
    started=now(UTC); snapshot=joinpath(DIRECTORY,"configuration"); mkpath(snapshot)
    previous_sha=isfile(PREVIOUS_MANIFEST) ? digest(PREVIOUS_MANIFEST) : "none"
    isfile(PREVIOUS_MANIFEST) && cp(PREVIOUS_MANIFEST,joinpath(snapshot,"previous-run-manifest.toml"))
    for (source,name) in ((joinpath(REPO,CONFIG),"run-config.toml"),(@__FILE__,"run_development_pilot.jl"),
        (joinpath(REPO,PLAN["selection_manifest"]),"cohort-manifest.toml"),(joinpath(REPO,PLAN["baseline_manifest"]),"baseline-lock.toml"),
        (joinpath(REPO,PLAN["comparison_rules"]),"comparison-rules.toml"))
        cp(source,joinpath(snapshot,name))
    end
    # Save every exact two-message request before the first model response.
    for input in INPUTS
        Set(keys(input))==Set(["document_id","genre","text"]) || error("Unexpected source metadata")
        save_json("documents/"*input["document_id"]*"/request",render_request(CONTRACT,input["text"]))
    end
    initial=sample_gpu(); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Both GPUs are required")
    api("/api/version","server-version")
    tags=api("/api/tags","installed-models")
    model=only(filter(model->canonical(model["name"])==canonical(MODEL),tags["models"]))
    model["digest"]==CONTRACT.config["model_pins"]["gemma_alias_digest"] || error("Model digest differs from frozen pin")
    api("/api/show","model-show";payload=Dict("model"=>MODEL))
    failures=String[]; results=Dict{String,Any}[]
    monitoring=Ref(true); healthy=Ref(true)
    monitor=@async while monitoring[]
        try healthy[] &= gpu_ids(sample_gpu())==gpu_ids(initial)
        catch error; healthy[]=false; push!(failures,"GPU telemetry: "*sprint(showerror,error)) end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    try
        for (index,(input,sidecar)) in enumerate(zip(INPUTS,SIDECARS))
            healthy[] || break
            id=input["document_id"]; prefix="documents/"*id
            println("Document $index/$(length(INPUTS)): $(input["genre"]) $id ($(sidecar["input_tokens"]) offline tokens)"); flush(stdout)
            t=time()
            try
                response=api("/v1/chat/completions",prefix*"/provider";payload=render_request(CONTRACT,input["text"]))
                running=api("/api/ps",prefix*"/running")
                result=diagnose(input,sidecar,response,time()-t,running)
                save_json(prefix*"/diagnostic",result); push!(results,result)
                println("  $(result["status"]); $(result["record_count"]) records; $(result["usage"]) tokens"); flush(stdout)
                if !all(values(result["runtime_checks"]))
                    push!(failures,"$id: runtime-policy mismatch"); break
                end
                healthy[] &= gpu_ids(sample_gpu())==gpu_ids(initial)
            catch error
                detail=sprint(showerror,error)
                result=Dict{String,Any}("document_id"=>id,"genre"=>input["genre"],"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-t)
                push!(results,result); save_json(prefix*"/diagnostic",result); push!(failures,"$id: $detail")
                println("Stopped: $detail"); flush(stdout); break
            end
        end
    finally
        monitoring[]=false; wait(monitor)
    end
    for input in INPUTS
        any(row->row["document_id"]==input["document_id"],results) && continue
        push!(results,Dict("document_id"=>input["document_id"],"genre"=>input["genre"],"attempted"=>false,"status"=>"not_attempted_after_stop"))
    end
    try api("/api/generate","unload";payload=Dict("model"=>MODEL,"keep_alive"=>0))
    catch error; push!(failures,"Unload: "*sprint(showerror,error)) end
    final_gpu=try sample_gpu() catch; Dict("gpus"=>Any[]) end
    gpu_ids(final_gpu)==gpu_ids(initial) || push!(failures,"GPU inventory changed")
    if !isempty(failures)
        since=Dates.format(started,"yyyy-mm-dd HH:MM:SS")*" UTC"
        for (name,args) in (("ollama-runtime.log",["-u","ollama"]),("kernel-gpu.log",["-k"]))
            try write(joinpath(DIRECTORY,name),read(Cmd(["journalctl","-b","--since="*since,"--no-pager",args...]),String))
            catch error; write(joinpath(DIRECTORY,name),sprint(showerror,error)) end
        end
    end
    save_json("document-results",results)
    groups=[Dict("genre"=>genre,"documents"=>count(row->row["genre"]==genre,results),
        "attempted"=>count(row->row["genre"]==genre && row["attempted"],results),
        "status_counts"=>Dict(status=>count(row->row["genre"]==genre && row["status"]==status,results) for status in sort(unique(row["status"] for row in results)))) for genre in sort(unique(row["genre"] for row in results))]
    report=Dict("version"=>"gemma-"*PLAN["version"],"status"=>isempty(failures) ? "completed" : "stopped_runtime_failure",
        "started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),"run_directory"=>relpath(DIRECTORY,ROOT),
        "baseline_id"=>CONTRACT.config["version"],"contract"=>contract_fingerprint(CONTRACT),"model"=>model,
        "run_config_sha256"=>digest(joinpath(REPO,CONFIG)),"cohort_manifest_sha256"=>digest(joinpath(REPO,PLAN["selection_manifest"])),
        "runner_sha256"=>digest(@__FILE__),"model_calls"=>count(row->row["attempted"],results),"reserved_input_files_opened"=>0,
        "repeat_explicitly_requested"=>REPEAT,"previous_run_manifest_sha256"=>previous_sha,
        "gpu_inventory_intact"=>gpu_ids(final_gpu)==gpu_ids(initial),"errors"=>failures,"groups"=>groups,"document_results"=>results,
        "comparison_status"=>"pending_separate_reference_link_and_scope_review","long_input_test_run"=>false,
        "artifacts"=>[Dict("path"=>relpath(joinpath(dir,name),ROOT),"bytes"=>filesize(joinpath(dir,name)),"sha256"=>digest(joinpath(dir,name))) for (dir,_,names) in walkdir(DIRECTORY) for name in sort(names)])
    open(io->TOML.print(io,report;sorted=true),joinpath(DIRECTORY,"summary.toml"),"w")
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println(JSON3.write(groups)); println("Saved $(PLAN["manifest_path"])")
end
main()
