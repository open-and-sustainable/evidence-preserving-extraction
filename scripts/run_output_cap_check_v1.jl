#!/usr/bin/env julia
# output-cap-check-v1: rerun one model's development answers that were cut off at the frozen
# output reserve, with the v5 protocol and the output cap of output-policy-v1 (only max_tokens
# changes). Documents, bounds, expected native prompt-token counts and caps were fixed by
# prepare_output_cap_check_v1.jl; every request is saved before the first model call.
# Stops on any runtime failure, except an answer that still reaches max_tokens with every other
# runtime check passing: it is recorded with its finish_reason and the run continues.
# --resume explicitly continues the latest run. Kernel and Ollama logs are always captured.
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","ExtractionContractV2.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","OutputPolicy.jl"))
using .ExtractionContract, .ExtractionContractV2, .LocalModelDiagnostics, .PromptExperiment, .OutputPolicy
const RESUME="--resume" in ARGS
const POSITIONAL=filter(!=("--resume"),ARGS)
length(POSITIONAL)==3 || error("Usage: julia --project=. scripts/run_output_cap_check_v1.jl DATA_ROOT CONFIG gemma|qwen [--resume]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(POSITIONAL[1])
const CONFIG=POSITIONAL[2]
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const KEY=POSITIONAL[3]
const SETTINGS=PLAN["models"][KEY]
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,CONTRACT.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
const OUTPUT=load_output_policy(joinpath(REPO,PLAN["output_policy"]),POLICY)
const BASE=render_prompt(CONTRACT)
const VARIANT=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],BASE)
const MANIFEST=joinpath(REPO,SETTINGS["manifest_path"])
isfile(MANIFEST) && !RESUME && error("Run already recorded for $KEY; use --resume to continue it explicitly")
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function verified_artifacts(manifest)
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("$(file["path"]) changed")
    end
end
const TOKENS=TOML.parsefile(joinpath(REPO,PLAN["token_manifest"]))
TOKENS["config_sha256"]==digest(joinpath(REPO,CONFIG)) || error("Run configuration changed after preparation")
TOKENS["contract"]==contract_fingerprint(CONTRACT) || error("Protocol changed after preparation")
TOKENS["variant_manifest_sha256"]==digest(joinpath(REPO,PLAN["variant_manifest"])) || error("v5 clarification changed after preparation")
TOKENS["output_policy_sha256"]==digest(joinpath(REPO,PLAN["output_policy"])) || error("Output policy changed after preparation")
TOKENS["output_policy_module_sha256"]==digest(joinpath(REPO,"src/OutputPolicy.jl")) || error("Output policy code changed after preparation")
verified_artifacts(TOKENS)
const ROWS=filter(r->r["model"]==KEY,jsonlines(joinpath(ROOT,PLAN["token_directory"],"tokens.jsonl")))
const TEXTS=Dict{String,String}()
for source in PLAN["sources"]
    cohort=TOML.parsefile(joinpath(REPO,source["selection_manifest"])); verified_artifacts(cohort)
    for input in jsonlines(joinpath(ROOT,source["cohort_directory"],"inputs.jsonl")); TEXTS[input["document_id"]]=input["text"]; end
end
function run_directory()
    base=joinpath(ROOT,PLAN["output_directory"],KEY)
    if RESUME
        existing=isdir(base) ? sort(readdir(base)) : String[]
        isempty(existing) && error("Nothing to resume")
        return joinpath(base,last(existing))
    end
    joinpath(base,Dates.format(now(UTC),"yyyymmddTHHMMSS"))
end
function diagnose(row,request,response,running,elapsed)
    choice=only(response["choices"]); message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output_v2(CONTRACT,output,TEXTS[row["document_id"]])
    loaded=only(filter(m->canonical(m["name"])==canonical(SETTINGS["alias"]),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    native=response["usage"]["prompt_tokens"]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "context_matches"=>loaded["context_length"]==POLICY["planned_context_tokens"],"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "model_digest_matches"=>loaded["digest"]==SETTINGS["digest"],
        "token_counts_consistent"=>native==row["expected_native_prompt_tokens"] && native<=row["input_token_bound"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    Dict{String,Any}("document_id"=>row["document_id"],"source"=>row["source"],"source_order"=>row["source_order"],"attempted"=>true,"status"=>status,
        "validation_issues"=>issues,"runtime_checks"=>checks,"finish_reason"=>choice["finish_reason"],"max_tokens"=>request["max_tokens"],
        "usage"=>response["usage"],"wall_seconds"=>elapsed,"input_token_bound"=>row["input_token_bound"],
        "expected_native_prompt_tokens"=>row["expected_native_prompt_tokens"],"cut_off_completion_tokens"=>row["cut_off_completion_tokens"],
        "record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"]))
end
function main()
    started=now(UTC); directory=run_directory()
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=OUTPUT["timeout_seconds"])
    snapshot=joinpath(directory,"configuration",Dates.format(started,"yyyymmddTHHMMSS")); mkpath(snapshot)
    for path in [CONFIG,PLAN["token_manifest"],PLAN["baseline_manifest"],PLAN["variant_manifest"],PLAN["variant_configuration"],PLAN["output_policy"],
        "src/ExtractionContractV2.jl","src/LocalModelDiagnostics.jl","src/PromptExperiment.jl","src/OutputPolicy.jl","scripts/run_output_cap_check_v1.jl"]
        target=joinpath(snapshot,path); mkpath(dirname(target)); cp(joinpath(REPO,path),target)
    end
    # Every exact request is saved (or verified unchanged) before the first model call.
    for row in ROWS
        request=apply_output_policy(replace_protocol(render_request(CONTRACT,TEXTS[row["document_id"]];model=SETTINGS["alias"]),BASE,VARIANT),OUTPUT,POLICY,row["input_token_bound"])
        request["max_tokens"]==row["max_tokens"] || error("Output cap differs from preparation")
        path=joinpath(directory,"documents",row["document_id"],"request.json")
        if isfile(path)
            JSON3.read(read(path,String),Dict{String,Any})==request || error("Saved request differs on resume")
        else
            save_json(store,"documents/"*row["document_id"]*"/request",request)
        end
    end
    initial=sample_gpu(store); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Both GPUs are required")
    tags=api(store,"/api/tags","installed-models-"*Dates.format(started,"yyyymmddTHHMMSS"))
    model=only(filter(m->canonical(m["name"])==canonical(SETTINGS["alias"]),tags["models"]))
    model["digest"]==SETTINGS["digest"] || error("Model digest differs from pin")
    api(store,"/api/version","server-version-"*Dates.format(started,"yyyymmddTHHMMSS"))
    failures=String[]; monitoring=Ref(true); healthy=Ref(true)
    monitor=@async while monitoring[]
        try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
        catch error; healthy[]=false; push!(failures,"GPU telemetry: "*sprint(showerror,error)) end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    try
        for (k,row) in enumerate(ROWS)
            healthy[] || (push!(failures,"GPU inventory changed"); break)
            id=row["document_id"]; prefix="documents/"*id
            saved=joinpath(directory,prefix,"diagnostic.json")
            isfile(saved) && JSON3.read(read(saved,String),Dict{String,Any})["status"]!="run_failure" && continue
            println("$KEY $k/$(length(ROWS)): $(row["source"]) $id (max_tokens $(row["max_tokens"]))"); flush(stdout)
            wall=time()
            try
                request=JSON3.read(read(joinpath(directory,prefix,"request.json"),String),Dict{String,Any})
                response=api(store,"/v1/chat/completions",prefix*"/provider";payload=request)
                running=api(store,"/api/ps",prefix*"/running")
                result=diagnose(row,request,response,running,time()-wall)
                save_json(store,prefix*"/diagnostic",result)
                println("  $(result["status"]); finish $(result["finish_reason"]); $(result["usage"]["completion_tokens"]) output tokens; $(result["record_count"]) records; $(round(Int,result["wall_seconds"])) s"); flush(stdout)
                failed=[check for (check,passed) in result["runtime_checks"] if !passed]
                cut_off=failed==["finished_normally"] && result["finish_reason"]=="length"
                cut_off && (println("  cut off at max_tokens; recorded, continuing"); flush(stdout))
                isempty(failed) || cut_off || (push!(failures,"$id: runtime-policy mismatch"); break)
            catch error
                detail=sprint(showerror,error)
                save_json(store,prefix*"/diagnostic",Dict("document_id"=>id,"source"=>row["source"],"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall))
                push!(failures,"$id: $detail"); println("Stopped: $detail"); flush(stdout); break
            end
        end
    finally
        monitoring[]=false; wait(monitor)
    end
    try api(store,"/api/generate","unload-"*Dates.format(started,"yyyymmddTHHMMSS");payload=Dict("model"=>SETTINGS["alias"],"keep_alive"=>0))
    catch error; push!(failures,"Unload: "*sprint(showerror,error)) end
    final=try sample_gpu(store) catch; Dict("gpus"=>Any[]) end
    gpu_ids(final)==gpu_ids(initial) || push!(failures,"GPU inventory changed")
    capture_logs(store,started)
    results=map(ROWS) do row
        path=joinpath(directory,"documents",row["document_id"],"diagnostic.json")
        isfile(path) ? JSON3.read(read(path,String),Dict{String,Any}) : Dict{String,Any}("document_id"=>row["document_id"],"source"=>row["source"],"attempted"=>false,"status"=>"not_attempted")
    end
    counts=Dict(s=>count(r->r["status"]==s,results) for s in unique(r["status"] for r in results))
    report=Dict("version"=>KEY*"-"*PLAN["version"],"status"=>isempty(failures) && get(counts,"not_attempted",0)==0 && !any(r->r["status"]=="run_failure",results) ? "completed" : "stopped_or_incomplete",
        "last_session_started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),"resumed"=>RESUME,"run_directory"=>relpath(directory,ROOT),
        "model"=>model,"contract"=>contract_fingerprint(CONTRACT),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),
        "output_policy_sha256"=>digest(joinpath(REPO,PLAN["output_policy"])),"request_timeout_seconds"=>OUTPUT["timeout_seconds"],
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"token_manifest_sha256"=>digest(joinpath(REPO,PLAN["token_manifest"])),"runner_sha256"=>digest(@__FILE__),
        "documents"=>length(results),"status_counts"=>counts,"cut_off_again"=>count(r->get(r,"finish_reason",nothing)=="length",results),
        "errors"=>failures,"reserved_input_files_opened"=>0,"document_results"=>results,"artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),MANIFEST,"w")
    println(JSON3.write(counts)); println("Saved $(SETTINGS["manifest_path"])")
end
main()
