#!/usr/bin/env julia
# Escalation pass of output-policy-v2 for one model: every answer of the listed source runs that
# reached its max_tokens is rerun once with the source's saved request, only max_tokens raised to
# min(context room, time cap), where the rate is measured on the source answers that ran to their cap.
# An answer that still reaches its cap, or whose cap cannot rise, goes on the resource-request list
# with the document's magnitude buckets. Every request is saved before the first model call.
# Stops on any other runtime failure; --resume explicitly continues the latest run.
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","ExtractionContractV2.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","OutputPolicyV2.jl"))
using .ExtractionContract, .ExtractionContractV2, .LocalModelDiagnostics, .OutputPolicyV2
const RESUME="--resume" in ARGS
const POSITIONAL=filter(!=("--resume"),ARGS)
length(POSITIONAL)==3 || error("Usage: julia --project=. scripts/run_output_escalation_v1.jl DATA_ROOT CONFIG gemma|qwen [--resume]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(POSITIONAL[1])
const CONFIG=POSITIONAL[2]
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const KEY=POSITIONAL[3]
const SETTINGS=PLAN["models"][KEY]
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,CONTRACT.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
const OUTPUT=load_output_policy_v2(joinpath(REPO,PLAN["output_policy"]),POLICY)
const CONTEXT=POLICY["planned_context_tokens"]  # the served context; checked on every answer through /api/ps
const MANIFEST=joinpath(REPO,SETTINGS["manifest_path"])
isfile(MANIFEST) && !RESUME && error("Run already recorded for $KEY; use --resume to continue it explicitly")
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
readjson(path)=JSON3.read(read(path,String),Dict{String,Any})
# Cohort texts and magnitude buckets, verified against their manifests.
const TEXTS=Dict{String,String}(); const BUCKETS=Dict{String,Any}()
for (name,cohort) in PLAN["cohorts"]
    manifest=TOML.parsefile(joinpath(REPO,cohort["selection_manifest"]))
    manifest["config_sha256"]==digest(joinpath(REPO,cohort["selection_configuration"])) || error("$name selection configuration changed")
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("$(file["path"]) changed")
    end
    for input in jsonlines(joinpath(ROOT,cohort["cohort_directory"],"inputs.jsonl")); TEXTS[input["document_id"]]=input["text"]; end
    for sidecar in jsonlines(joinpath(ROOT,cohort["cohort_directory"],"sidecars.jsonl")); BUCKETS[sidecar["document_id"]]=sidecar["buckets"]; end
end
# Source answers that reached their cap.
function sources()
    rows=Dict{String,Any}[]; full=Dict{String,Any}[]
    for path in SETTINGS["source_manifests"]
        run=TOML.parsefile(joinpath(REPO,path))
        run["status"]=="completed" || error("$path is not complete")
        run["model"]["digest"]==SETTINGS["digest"] || error("$path used another model")
        run["contract"]==contract_fingerprint(CONTRACT) || error("$path used another protocol")
        for r in run["document_results"]
            r["status"]=="runtime_protocol_issue" || continue
            failed=[k for (k,v) in r["runtime_checks"] if !v]
            request_path=joinpath(ROOT,run["run_directory"],"documents",r["document_id"],"request.json")
            request=readjson(request_path)
            failed==["finished_normally"] && r["usage"]["completion_tokens"]==request["max_tokens"] || continue
            push!(full,merge(r,Dict("max_tokens"=>request["max_tokens"],"finish_reason"=>"length")))
            push!(rows,Dict{String,Any}("document_id"=>r["document_id"],"cohort"=>r["source"],"source_manifest"=>path,
                "source_request"=>request_path,"source_max_tokens"=>request["max_tokens"],"input_token_bound"=>r["input_token_bound"],
                "expected_native_prompt_tokens"=>r["usage"]["prompt_tokens"],"source_records"=>r["record_count"]))
        end
    end
    rows,seconds_per_output_token(full)
end
const ROWS,RATE=sources()
for row in ROWS
    cap,limited=escalation_cap(OUTPUT,POLICY,CONTEXT,row["input_token_bound"],RATE)
    row["max_tokens"]=cap; row["limited_by"]=limited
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
function diagnose(row,response,running,elapsed)
    choice=only(response["choices"]); message=choice["message"]; content=something(message["content"],"")
    output=try JSON3.read(content,Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output_v2(CONTRACT,output,TEXTS[row["document_id"]])
    loaded=only(filter(m->canonical(m["name"])==canonical(SETTINGS["alias"]),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    native=response["usage"]["prompt_tokens"]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "context_matches"=>loaded["context_length"]==CONTEXT,"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "model_digest_matches"=>loaded["digest"]==SETTINGS["digest"],"token_counts_consistent"=>native==row["expected_native_prompt_tokens"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    merge(Dict{String,Any}(k=>row[k] for k in ("document_id","cohort","source_manifest","source_max_tokens","limited_by","input_token_bound","source_records")),
        Dict{String,Any}("attempted"=>true,"status"=>status,"validation_issues"=>issues,"runtime_checks"=>checks,"finish_reason"=>choice["finish_reason"],
        "max_tokens"=>row["max_tokens"],"usage"=>response["usage"],"wall_seconds"=>elapsed,"records_reached"=>records_reached(content),
        "record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"])))
end
function request_entry(row,kind,result)
    resource_request(kind;model=KEY,document_id=row["document_id"],source=row["cohort"],served_context=CONTEXT,
        input_token_bound=row["input_token_bound"],buckets=get(BUCKETS,row["document_id"],Dict("all_fields"=>["missing_sidecar"])),
        native_prompt_tokens=row["expected_native_prompt_tokens"],max_tokens=row["max_tokens"],
        completion_tokens=isnothing(result) ? nothing : result["usage"]["completion_tokens"],
        records=isnothing(result) ? row["source_records"] : result["records_reached"],seconds_per_output_token=RATE,request_policy=POLICY)
end
function main()
    started=now(UTC); directory=run_directory()
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=OUTPUT["maximum_request_seconds"])
    snapshot=joinpath(directory,"configuration",Dates.format(started,"yyyymmddTHHMMSS")); mkpath(snapshot)
    for path in [CONFIG,PLAN["baseline_manifest"],PLAN["output_policy"],SETTINGS["source_manifests"]...,
        "src/ExtractionContractV2.jl","src/LocalModelDiagnostics.jl","src/OutputPolicyV2.jl","scripts/run_output_escalation_v1.jl"]
        target=joinpath(snapshot,path); mkpath(dirname(target)); cp(joinpath(REPO,path),target)
    end
    escalated=filter(r->r["max_tokens"]>r["source_max_tokens"],ROWS)
    # Every exact request is saved (or verified unchanged) before the first model call.
    for row in escalated
        request=escalate_request(readjson(row["source_request"]),row["max_tokens"])
        path=joinpath(directory,"documents",row["document_id"],"request.json")
        if isfile(path)
            readjson(path)==request || error("Saved request differs on resume")
        else
            save_json(store,"documents/"*row["document_id"]*"/request",request)
        end
    end
    failures=String[]; model=nothing
    if !isempty(escalated)
        initial=sample_gpu(store); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Both GPUs are required")
        tags=api(store,"/api/tags","installed-models-"*Dates.format(started,"yyyymmddTHHMMSS"))
        model=only(filter(m->canonical(m["name"])==canonical(SETTINGS["alias"]),tags["models"]))
        model["digest"]==SETTINGS["digest"] || error("Model digest differs from pin")
        api(store,"/api/version","server-version-"*Dates.format(started,"yyyymmddTHHMMSS"))
        monitoring=Ref(true); healthy=Ref(true)
        monitor=@async while monitoring[]
            try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
            catch error; healthy[]=false; push!(failures,"GPU telemetry: "*sprint(showerror,error)) end
            sleep(PLAN["telemetry_interval_seconds"])
        end
        try
            for (k,row) in enumerate(escalated)
                healthy[] || (push!(failures,"GPU inventory changed"); break)
                id=row["document_id"]; prefix="documents/"*id
                saved=joinpath(directory,prefix,"diagnostic.json")
                isfile(saved) && readjson(saved)["status"]!="run_failure" && continue
                println("$KEY $k/$(length(escalated)): $(row["cohort"]) $id (max_tokens $(row["source_max_tokens"]) -> $(row["max_tokens"]), set by $(row["limited_by"]))"); flush(stdout)
                wall=time()
                try
                    request=readjson(joinpath(directory,prefix,"request.json"))
                    response=api(store,"/v1/chat/completions",prefix*"/provider";payload=request)
                    running=api(store,"/api/ps",prefix*"/running")
                    result=diagnose(row,response,running,time()-wall)
                    save_json(store,prefix*"/diagnostic",result)
                    println("  $(result["status"]); finish $(result["finish_reason"]); $(result["usage"]["completion_tokens"]) output tokens; $(result["record_count"]) records; $(round(Int,result["wall_seconds"])) s"); flush(stdout)
                    failed=[check for (check,passed) in result["runtime_checks"] if !passed]
                    cut_off=failed==["finished_normally"] && result["finish_reason"]=="length"
                    cut_off && (println("  still cut off; listed as a resource request, continuing"); flush(stdout))
                    isempty(failed) || cut_off || (push!(failures,"$id: runtime-policy mismatch"); break)
                catch error
                    detail=sprint(showerror,error)
                    save_json(store,prefix*"/diagnostic",Dict("document_id"=>id,"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall))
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
    end
    results=Dict{String,Any}[]; requests=Dict{String,Any}[]
    for row in ROWS
        if row["max_tokens"]<=row["source_max_tokens"]
            push!(results,merge(row,Dict{String,Any}("attempted"=>false,"status"=>"cap_cannot_rise")))
            push!(requests,request_entry(row,row["limited_by"]=="context" ? "output_exceeds_context_room" : "output_exceeds_time_budget",nothing))
            continue
        end
        path=joinpath(directory,"documents",row["document_id"],"diagnostic.json")
        result=isfile(path) ? readjson(path) : Dict{String,Any}("document_id"=>row["document_id"],"attempted"=>false,"status"=>"not_attempted")
        push!(results,result)
        get(result,"finish_reason",nothing)=="length" &&
            push!(requests,request_entry(row,row["limited_by"]=="context" ? "output_exceeds_context_room" : "output_exceeds_time_budget",result))
    end
    save_json(store,"resource-requests",requests)
    counts=Dict(s=>count(r->r["status"]==s,results) for s in unique(r["status"] for r in results))
    report=Dict("version"=>KEY*"-"*PLAN["version"],
        "status"=>isempty(failures) && !any(r->r["status"] in ("not_attempted","run_failure"),results) ? "completed" : "stopped_or_incomplete",
        "last_session_started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),"resumed"=>RESUME,"run_directory"=>relpath(directory,ROOT),
        "model"=>something(model,Dict("alias"=>SETTINGS["alias"],"digest"=>SETTINGS["digest"],"loaded"=>false)),"contract"=>contract_fingerprint(CONTRACT),
        "output_policy_sha256"=>digest(joinpath(REPO,PLAN["output_policy"])),"output_policy_module_sha256"=>digest(joinpath(REPO,"src/OutputPolicyV2.jl")),
        "served_context_tokens"=>CONTEXT,"seconds_per_output_token"=>something(RATE,"no_source_answer_ran_to_its_cap"),
        "request_timeout_seconds"=>OUTPUT["maximum_request_seconds"],"config_sha256"=>digest(joinpath(REPO,CONFIG)),"runner_sha256"=>digest(@__FILE__),
        "source_manifest_sha256"=>Dict(p=>digest(joinpath(REPO,p)) for p in SETTINGS["source_manifests"]),
        "documents"=>length(results),"status_counts"=>counts,"errors"=>failures,"reserved_input_files_opened"=>0,
        "document_results"=>results,"resource_requests"=>requests,"resource_requests_by_magnitude"=>magnitude_counts(requests),
        "artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),MANIFEST,"w")
    println(JSON3.write(counts)," resource requests: ",length(requests)); println("Saved $(SETTINGS["manifest_path"])")
end
main()
