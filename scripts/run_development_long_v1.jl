#!/usr/bin/env julia
# Run one model over the development-long-v1 cohort (the 19 long development news documents)
# with the development-full-v5 protocol under output-policy-v2. First pass: every admitted
# document with max_tokens = base_output_tokens; every request is saved before the first model
# call. Escalation: every first-pass answer that reached its cap is rerun once with only
# max_tokens raised to min(context room, time cap), the rate measured on this run's first-pass
# answers that ran to their cap; escalated requests are saved before the first escalation call.
# Documents not admitted, and answers that still reach their cap, go on the resource-request
# list with their magnitude buckets. Each native prompt-token count must equal the exact count
# fixed before inference (Gemma from the length audit, Qwen by the checked Julia counter). Stops on any other runtime failure;
# --resume explicitly continues the latest run.
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","ExtractionContractV2.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","OutputPolicyV2.jl"))
using .ExtractionContract, .ExtractionContractV2, .LocalModelDiagnostics, .PromptExperiment, .OutputPolicyV2
const RESUME="--resume" in ARGS
const POSITIONAL=filter(!=("--resume"),ARGS)
length(POSITIONAL)==3 || error("Usage: julia --project=. scripts/run_development_long_v1.jl DATA_ROOT CONFIG gemma|qwen [--resume]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(POSITIONAL[1])
const CONFIG=POSITIONAL[2]
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const KEY=POSITIONAL[3]
const SETTINGS=PLAN["models"][KEY]
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,CONTRACT.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
const BASE=render_prompt(CONTRACT)
const VARIANT=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],BASE)
const OUTPUT=load_output_policy_v2(joinpath(REPO,PLAN["output_policy"]),POLICY)
const CONTEXT=POLICY["planned_context_tokens"]  # the served context; checked on every answer through /api/ps
SETTINGS["count_method"] in ("exact_from_length_audit","exact_from_julia_counter") || error("Unknown count method")
const MANIFEST=joinpath(REPO,SETTINGS["manifest_path"])
isfile(MANIFEST) && !RESUME && error("Run already recorded for $KEY; use --resume to continue it explicitly")
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
readjson(path)=JSON3.read(read(path,String),Dict{String,Any})
const COHORT=TOML.parsefile(joinpath(REPO,PLAN["selection_manifest"]))
const TOKENS=TOML.parsefile(joinpath(REPO,PLAN["token_manifest"]))
COHORT["config_sha256"]==TOKENS["config_sha256"]==digest(joinpath(REPO,CONFIG)) || error("Run configuration changed after the cohort was fixed")
TOKENS["contract"]==contract_fingerprint(CONTRACT) || error("Protocol changed after counting")
TOKENS["variant_manifest_sha256"]==digest(joinpath(REPO,PLAN["variant_manifest"])) || error("Clarification changed after counting")
TOKENS["output_policy_sha256"]==digest(joinpath(REPO,PLAN["output_policy"])) || error("Output policy changed after counting")
TOKENS["development_full_v5"][KEY]["manifest_sha256"]==digest(joinpath(REPO,SETTINGS["v5_manifest"])) || error("development-full-v5 record changed after counting")
haskey(SETTINGS,"counter_module") && !(TOKENS["development_full_v5"][KEY]["counter_module_sha256"]==digest(joinpath(REPO,SETTINGS["counter_module"])) &&
    TOKENS["development_full_v5"][KEY]["counter_check_manifest_sha256"]==digest(joinpath(REPO,SETTINGS["counter_check_manifest"]))) &&
    error("Qwen token counter or its check changed after counting")
for file in [COHORT["artifacts"];TOKENS["artifacts"]]
    path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Fixed cohort or counts changed: $(file["path"])")
end
const INPUTS=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"inputs.jsonl"))
const SIDECARS=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"sidecars.jsonl"))
const COUNTS=jsonlines(joinpath(ROOT,PLAN["token_directory"],"tokens.jsonl"))
getindex.(INPUTS,"document_id")==getindex.(SIDECARS,"document_id")==getindex.(COUNTS,"document_id")==getindex.(COHORT["selected_documents"],"document_id") || error("Fixed order changed")
const DOCUMENTS=[(input=i,sidecar=s,count=c) for (i,s,c) in zip(INPUTS,SIDECARS,COUNTS)]
const ADMITTED=filter(d->d.count["admitted"][KEY],DOCUMENTS)
bound(d)=d.count[SETTINGS["token_field"]]
function run_directory()
    base=joinpath(ROOT,PLAN["output_directory"],KEY)
    if RESUME
        existing=isdir(base) ? sort(readdir(base)) : String[]
        isempty(existing) && error("Nothing to resume")
        return joinpath(base,last(existing))
    end
    joinpath(base,Dates.format(now(UTC),"yyyymmddTHHMMSS"))
end
function diagnose(d,request,response,running,elapsed,pass)
    choice=only(response["choices"]); message=choice["message"]; content=something(message["content"],"")
    output=try JSON3.read(content,Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output_v2(CONTRACT,output,d.input["text"])
    loaded=only(filter(m->canonical(m["name"])==canonical(SETTINGS["alias"]),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    native=response["usage"]["prompt_tokens"]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "context_matches"=>loaded["context_length"]==CONTEXT,"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "model_digest_matches"=>loaded["digest"]==SETTINGS["digest"],
        "token_counts_consistent"=>native==d.count[KEY*"_expected_native_prompt_tokens"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    Dict{String,Any}("document_id"=>d.input["document_id"],"order"=>d.sidecar["order"],"pass"=>pass,"attempted"=>true,"status"=>status,
        "validation_issues"=>issues,"runtime_checks"=>checks,"finish_reason"=>choice["finish_reason"],"max_tokens"=>request["max_tokens"],
        "usage"=>response["usage"],"wall_seconds"=>elapsed,"input_token_bound"=>bound(d),"count_method"=>SETTINGS["count_method"],
        "records_reached"=>records_reached(content),"record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"]))
end
"""An answer that reached its cap with every other runtime check passing."""
reached_cap(r)=r["status"]=="runtime_protocol_issue" && [k for (k,v) in r["runtime_checks"] if !v]==["finished_normally"] &&
    r["finish_reason"]=="length" && r["usage"]["completion_tokens"]==r["max_tokens"]
"""Run each document's saved request for one pass; true if the pass completed without a stop."""
function run_pass!(store,directory,documents,pass,healthy,failures)
    for (k,d) in enumerate(documents)
        healthy[] || (push!(failures,"GPU inventory changed"); return false)
        id=d.input["document_id"]; prefix=joinpath("documents",id,pass)
        saved=joinpath(directory,prefix,"diagnostic.json")
        isfile(saved) && readjson(saved)["status"]!="run_failure" && continue
        request=readjson(joinpath(directory,prefix,"request.json"))
        println("$KEY $pass $k/$(length(documents)): $id ($(bound(d)) input tokens, max_tokens $(request["max_tokens"]))"); flush(stdout)
        wall=time()
        try
            response=api(store,"/v1/chat/completions",prefix*"/provider";payload=request)
            running=api(store,"/api/ps",prefix*"/running")
            result=diagnose(d,request,response,running,time()-wall,pass)
            save_json(store,prefix*"/diagnostic",result)
            println("  $(result["status"]); finish $(result["finish_reason"]); $(result["usage"]["completion_tokens"]) output tokens; $(result["record_count"]) records; $(round(Int,result["wall_seconds"])) s"); flush(stdout)
            if reached_cap(result)
                println("  reached its cap; recorded, continuing"); flush(stdout)
            elseif !all(values(result["runtime_checks"]))
                push!(failures,"$id $pass: runtime-policy mismatch"); return false
            end
        catch error
            detail=sprint(showerror,error)
            save_json(store,prefix*"/diagnostic",Dict("document_id"=>id,"order"=>d.sidecar["order"],"pass"=>pass,"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall))
            push!(failures,"$id $pass: $detail"); println("Stopped: $detail"); flush(stdout); return false
        end
    end
    true
end
function save_or_verify(store,directory,relative,request)
    path=joinpath(directory,relative*".json")
    if isfile(path)
        readjson(path)==request || error("Saved request differs on resume: $relative")
    else
        save_json(store,relative,request)
    end
end
diagnostic(directory,d,pass)=(p=joinpath(directory,"documents",d.input["document_id"],pass,"diagnostic.json"); isfile(p) ? readjson(p) : nothing)
function entry(kind,d;result=nothing,rate=nothing,cap=nothing)
    e=resource_request(kind;model=KEY,document_id=d.input["document_id"],source=PLAN["version"],served_context=CONTEXT,
        input_token_bound=bound(d),buckets=d.sidecar["buckets"],
        native_prompt_tokens=isnothing(result) ? nothing : result["usage"]["prompt_tokens"],max_tokens=cap,
        completion_tokens=isnothing(result) ? nothing : result["usage"]["completion_tokens"],
        records=isnothing(result) ? nothing : result["records_reached"],seconds_per_output_token=rate,request_policy=isnothing(rate) ? nothing : POLICY)
    e["input_count_method"]=SETTINGS["count_method"]
    e
end
function main()
    started=now(UTC); directory=run_directory()
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=OUTPUT["maximum_request_seconds"])
    snapshot=joinpath(directory,"configuration",Dates.format(started,"yyyymmddTHHMMSS")); mkpath(snapshot)
    for path in [CONFIG,PLAN["selection_manifest"],PLAN["token_manifest"],PLAN["baseline_manifest"],PLAN["variant_manifest"],PLAN["variant_configuration"],
        PLAN["output_policy"],SETTINGS["v5_manifest"],[get(SETTINGS,k,nothing) for k in ("counter_module","counter_check_manifest") if haskey(SETTINGS,k)]...,"src/ExtractionContractV2.jl","src/LocalModelDiagnostics.jl","src/PromptExperiment.jl",
        "src/OutputPolicyV2.jl","scripts/run_development_long_v1.jl"]
        target=joinpath(snapshot,path); mkpath(dirname(target)); cp(joinpath(REPO,path),target)
    end
    # Every first-pass request is saved (or verified unchanged) before the first model call.
    for d in ADMITTED
        request=replace_protocol(render_request(CONTRACT,d.input["text"];model=SETTINGS["alias"]),BASE,VARIANT)
        request["max_tokens"]==OUTPUT["base_output_tokens"] || error("First-pass cap differs from output-policy-v2")
        save_or_verify(store,directory,joinpath("documents",d.input["document_id"],"first-pass","request"),request)
    end
    failures=String[]; model=nothing; rate=nothing; caps=Dict{String,Tuple{Int,String}}()
    if !isempty(ADMITTED)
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
            if run_pass!(store,directory,ADMITTED,"first-pass",healthy,failures)
                answers=[diagnostic(directory,d,"first-pass") for d in ADMITTED]
                rate=seconds_per_output_token(answers)
                capped=[d for (d,r) in zip(ADMITTED,answers) if reached_cap(r)]
                for d in capped; caps[d.input["document_id"]]=escalation_cap(OUTPUT,POLICY,CONTEXT,bound(d),rate); end
                rising=filter(d->caps[d.input["document_id"]][1]>OUTPUT["base_output_tokens"],capped)
                # Escalated requests are saved (or verified unchanged) before the first escalation call.
                for d in rising
                    prefix=joinpath("documents",d.input["document_id"])
                    save_or_verify(store,directory,joinpath(prefix,"escalation","request"),
                        escalate_request(readjson(joinpath(directory,prefix,"first-pass","request.json")),caps[d.input["document_id"]][1]))
                end
                run_pass!(store,directory,rising,"escalation",healthy,failures)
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
    # Per document: both answers, the one used, and any resource request.
    results=Dict{String,Any}[]; requests=Dict{String,Any}[]
    for d in DOCUMENTS
        id=d.input["document_id"]; row=Dict{String,Any}("document_id"=>id,"order"=>d.sidecar["order"],"input_token_bound"=>bound(d),
            "count_method"=>SETTINGS["count_method"],"admitted"=>d.count["admitted"][KEY])
        if !row["admitted"]
            row["status"]="not_admitted"; row["answer_used"]="none"
            push!(requests,entry("input_exceeds_context",d)); push!(results,row); continue
        end
        initial_answer=diagnostic(directory,d,"first-pass"); second=diagnostic(directory,d,"escalation")
        isnothing(initial_answer) || (row["first_pass"]=initial_answer)
        isnothing(second) || (row["escalation"]=second)
        if haskey(caps,id)
            cap,limited=caps[id]; row["escalation_cap"]=cap; row["escalation_limited_by"]=limited
            kind=limited=="context" ? "output_exceeds_context_room" : "output_exceeds_time_budget"
            if cap<=OUTPUT["base_output_tokens"]
                push!(requests,entry(kind,d;result=initial_answer,rate,cap=OUTPUT["base_output_tokens"]))
            elseif !isnothing(second) && second["status"]!="run_failure" && reached_cap(second)
                push!(requests,entry(kind,d;result=second,rate,cap))
            end
        end
        used=!isnothing(second) && second["status"]!="run_failure" && second["finish_reason"]=="stop" ? second : initial_answer
        row["answer_used"]=isnothing(used) ? "none" : used===second ? "escalation" : "first_pass"
        row["status"]=isnothing(used) ? "not_attempted" : used["status"]
        push!(results,row)
    end
    save_json(store,"resource-requests",requests)
    counts=Dict(s=>count(r->r["status"]==s,results) for s in unique(r["status"] for r in results))
    unfinished(r)=isnothing(r) || r["status"]=="run_failure"
    pending=any(r->r["status"] in ("not_attempted","run_failure"),results) ||
        any(r->get(r,"escalation_cap",0)>OUTPUT["base_output_tokens"] && unfinished(get(r,"escalation",nothing)),results)
    report=Dict("version"=>KEY*"-"*PLAN["version"],"status"=>isempty(failures) && !pending ? "completed" : "stopped_or_incomplete",
        "last_session_started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),"resumed"=>RESUME,"run_directory"=>relpath(directory,ROOT),
        "model"=>something(model,Dict("alias"=>SETTINGS["alias"],"digest"=>SETTINGS["digest"],"loaded"=>false)),"contract"=>contract_fingerprint(CONTRACT),
        "variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),"output_policy_sha256"=>digest(joinpath(REPO,PLAN["output_policy"])),
        "output_policy_module_sha256"=>digest(joinpath(REPO,"src/OutputPolicyV2.jl")),"served_context_tokens"=>CONTEXT,
        "seconds_per_output_token"=>something(rate,"no_first_pass_answer_ran_to_its_cap"),"request_timeout_seconds"=>OUTPUT["maximum_request_seconds"],
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"cohort_manifest_sha256"=>digest(joinpath(REPO,PLAN["selection_manifest"])),
        "token_manifest_sha256"=>digest(joinpath(REPO,PLAN["token_manifest"])),"runner_sha256"=>digest(@__FILE__),
        "documents"=>length(results),"admitted_documents"=>length(ADMITTED),"escalated_documents"=>count(r->haskey(r,"escalation"),results),
        "status_counts"=>counts,"errors"=>failures,"reserved_input_files_opened"=>0,
        "document_results"=>results,"resource_requests"=>requests,"resource_requests_by_magnitude"=>magnitude_counts(requests),
        "artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),MANIFEST,"w")
    println(JSON3.write(counts)," resource requests: ",length(requests)); println("Saved $(SETTINGS["manifest_path"])")
end
main()
