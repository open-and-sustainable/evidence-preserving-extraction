#!/usr/bin/env julia
# Run one model over the fixed development-money-v1 cohort (development news articles
# stating a dollar amount of damage or losses near a weather term) with the frozen
# extraction-v2 protocol plus the damage-field clarification v4, as development-full-v4.
# Outputs are checked by the frozen validators. Every request is saved before the first
# model call. Input size: each native prompt-token count must stay within the bound
# fixed by prepare_development_money_v1.jl; no tokenizer library is used.
# Stops on any runtime failure, except an answer cut off at the output cap (finish_reason
# "length") with every other runtime check passing: that document is recorded as
# runtime_protocol_issue with its finish_reason and the run continues.
# --resume explicitly continues the latest run.
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","ExtractionContractV2.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
using .ExtractionContract, .ExtractionContractV2, .LocalModelDiagnostics, .PromptExperiment
const RESUME="--resume" in ARGS
# Runtime only: how long to wait for one response. Gemma generates about 8 tokens/s on the two
# GPUs, so the protocol's 900 s cannot cover the 8192-token output reserve. Outputs do not depend on it.
const TIMEOUT_OPTION=filter(a->startswith(a,"--timeout-seconds="),ARGS)
const POSITIONAL=filter(a->a!="--resume" && !startswith(a,"--timeout-seconds="),ARGS)
length(POSITIONAL)==3 || error("Usage: julia --project=. scripts/run_development_money_v1.jl DATA_ROOT CONFIG gemma|qwen [--resume] [--timeout-seconds=N]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(POSITIONAL[1])
const CONFIG=POSITIONAL[2]
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const KEY=POSITIONAL[3]
const SETTINGS=PLAN["models"][KEY]
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
const TIMEOUT=isempty(TIMEOUT_OPTION) ? POLICY["timeout_seconds"] : parse(Int,last(split(only(TIMEOUT_OPTION),"=")))
digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,CONTRACT.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
const BASE=render_prompt(CONTRACT)
const VARIANT=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],BASE)
const MANIFEST=joinpath(REPO,SETTINGS["manifest_path"])
isfile(MANIFEST) && !RESUME && error("Run already recorded for $KEY; use --resume to continue it explicitly")
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
const COHORT=TOML.parsefile(joinpath(REPO,PLAN["selection_manifest"]))
COHORT["config_sha256"]==digest(joinpath(REPO,PLAN["selection_configuration"])) || error("Selection configuration changed")
const TOKENS=TOML.parsefile(joinpath(REPO,PLAN["token_manifest"]))
TOKENS["config_sha256"]==digest(joinpath(REPO,CONFIG)) || error("Run configuration changed after token counting")
TOKENS["contract"]==contract_fingerprint(CONTRACT) || error("Protocol changed after token counting")
TOKENS["variant_manifest_sha256"]==digest(joinpath(REPO,PLAN["variant_manifest"])) || error("Damage clarification changed after token counting")
TOKENS["fixed_part"][KEY]["manifest_sha256"]==digest(joinpath(REPO,SETTINGS["fixed_part_manifest"])) || error("development-full-v4 record changed after token counting")
for file in TOKENS["artifacts"]
    path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Token counts changed")
end
for file in COHORT["artifacts"]
    path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Fixed cohort changed")
end
const INPUTS=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"inputs.jsonl"))
const SIDECARS=jsonlines(joinpath(ROOT,PLAN["token_directory"],"tokens.jsonl"))
getindex.(INPUTS,"document_id")==getindex.(COHORT["selected_documents"],"document_id")==getindex.(SIDECARS,"document_id") || error("Fixed order changed")
function run_directory()
    base=joinpath(ROOT,PLAN["output_directory"],KEY)
    if RESUME
        existing=isdir(base) ? sort(readdir(base)) : String[]
        isempty(existing) && error("Nothing to resume")
        return joinpath(base,last(existing))
    end
    joinpath(base,Dates.format(now(UTC),"yyyymmddTHHMMSS"))
end
function diagnose(input,sidecar,response,running,elapsed)
    choice=only(response["choices"]); message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output_v2(CONTRACT,output,input["text"])
    loaded=only(filter(m->canonical(m["name"])==canonical(SETTINGS["alias"]),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    offline=sidecar[SETTINGS["token_field"]]; native=response["usage"]["prompt_tokens"]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "context_matches"=>loaded["context_length"]==POLICY["planned_context_tokens"],"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "model_digest_matches"=>loaded["digest"]==SETTINGS["digest"],
        "token_count_within_bound"=>native<=offline)
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    Dict{String,Any}("document_id"=>input["document_id"],"order"=>sidecar["order"],"attempted"=>true,"status"=>status,
        "validation_issues"=>issues,"runtime_checks"=>checks,"finish_reason"=>choice["finish_reason"],"usage"=>response["usage"],"wall_seconds"=>elapsed,
        "input_token_bound"=>offline,"bound_minus_native_prompt_tokens"=>offline-native,
        "record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"]))
end
function main()
    started=now(UTC); directory=run_directory()
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=TIMEOUT)
    snapshot=joinpath(directory,"configuration",Dates.format(started,"yyyymmddTHHMMSS")); mkpath(snapshot)
    for path in [CONFIG,PLAN["selection_manifest"],PLAN["token_manifest"],PLAN["baseline_manifest"],PLAN["variant_manifest"],PLAN["variant_configuration"],SETTINGS["fixed_part_manifest"],
        "src/ExtractionContractV2.jl","src/LocalModelDiagnostics.jl","src/PromptExperiment.jl","scripts/run_development_money_v1.jl"]
        target=joinpath(snapshot,path); mkpath(dirname(target)); cp(joinpath(REPO,path),target)
    end
    # Every exact request is saved (or verified unchanged) before the first model call.
    for input in INPUTS
        request=replace_protocol(render_request(CONTRACT,input["text"];model=SETTINGS["alias"]),BASE,VARIANT)
        path=joinpath(directory,"documents",input["document_id"],"request.json")
        if isfile(path)
            JSON3.read(read(path,String),Dict{String,Any})==request || error("Saved request differs on resume")
        else
            save_json(store,"documents/"*input["document_id"]*"/request",request)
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
        for (input,sidecar) in zip(INPUTS,SIDECARS)
            healthy[] || (push!(failures,"GPU inventory changed"); break)
            id=input["document_id"]; prefix="documents/"*id
            saved=joinpath(directory,prefix,"diagnostic.json")
            if isfile(saved) && JSON3.read(read(saved,String),Dict{String,Any})["status"]!="run_failure"
                continue
            end
            println("$KEY $(sidecar["order"])/$(length(INPUTS)): $id ($(sidecar[SETTINGS["token_field"]]) tokens)"); flush(stdout)
            wall=time()
            try
                request=JSON3.read(read(joinpath(directory,prefix,"request.json"),String),Dict{String,Any})
                response=api(store,"/v1/chat/completions",prefix*"/provider";payload=request)
                running=api(store,"/api/ps",prefix*"/running")
                result=diagnose(input,sidecar,response,running,time()-wall)
                save_json(store,prefix*"/diagnostic",result)
                println("  $(result["status"]); $(result["record_count"]) records; $(round(Int,result["wall_seconds"])) s"); flush(stdout)
                failed=[check for (check,passed) in result["runtime_checks"] if !passed]
                cut_off=failed==["finished_normally"] && result["finish_reason"]=="length"
                cut_off && (println("  cut off at the output cap; recorded, continuing"); flush(stdout))
                isempty(failed) || cut_off || (push!(failures,"$id: runtime-policy mismatch"); break)
            catch error
                detail=sprint(showerror,error)
                save_json(store,prefix*"/diagnostic",Dict("document_id"=>id,"order"=>sidecar["order"],"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall))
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
    isempty(failures) || capture_logs(store,started)
    results=map(zip(INPUTS,SIDECARS)) do (input,sidecar)
        path=joinpath(directory,"documents",input["document_id"],"diagnostic.json")
        isfile(path) ? JSON3.read(read(path,String),Dict{String,Any}) : Dict{String,Any}("document_id"=>input["document_id"],"order"=>sidecar["order"],"attempted"=>false,"status"=>"not_attempted")
    end
    counts=Dict(s=>count(r->r["status"]==s,results) for s in unique(r["status"] for r in results))
    report=Dict("version"=>KEY*"-"*PLAN["version"],"status"=>isempty(failures) && get(counts,"not_attempted",0)==0 ? "completed" : "stopped_or_incomplete",
        "last_session_started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),"resumed"=>RESUME,"request_timeout_seconds"=>TIMEOUT,"run_directory"=>relpath(directory,ROOT),
        "model"=>model,"contract"=>contract_fingerprint(CONTRACT),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "cohort_manifest_sha256"=>digest(joinpath(REPO,PLAN["selection_manifest"])),"token_manifest_sha256"=>digest(joinpath(REPO,PLAN["token_manifest"])),"runner_sha256"=>digest(@__FILE__),
        "documents"=>length(results),"status_counts"=>counts,"errors"=>failures,"reserved_input_files_opened"=>0,"long_input_stage_run"=>false,
        "document_results"=>results,"artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),MANIFEST,"w")
    println(JSON3.write(counts)); println("Saved $(SETTINGS["manifest_path"])")
end
main()
