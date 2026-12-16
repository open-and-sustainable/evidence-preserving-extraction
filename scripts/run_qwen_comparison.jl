#!/usr/bin/env julia
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","SyntheticDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","QwenTokenizer.jl"))
using .ExtractionContract, .SyntheticDiagnostics, .LocalModelDiagnostics, .QwenTokenizer
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/run_qwen_comparison.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(first(ARGS))
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/qwen-comparison-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
isfile(joinpath(REPO,PLAN["manifest_path"])) && error("Comparison attempt already recorded; use a new version for a controlled repeat")
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
const RUNTIME=TOML.parsefile(joinpath(REPO,PLAN["runtime_manifest"]))
RUNTIME["passed"] || error("Qwen runtime did not pass")
canonical(RUNTIME["model_alias"]["name"])==canonical(PLAN["model"]) || error("Runtime used another model")
RUNTIME["base_model"]["digest"]==PLAN["base_model_digest"] || error("Runtime base pin differs")
PLAN["context_tokens"]==POLICY["planned_context_tokens"] && PLAN["response_tokens"]==POLICY["output_reserve_tokens"] || error("Shared context/output policy changed")
PLAN["seed"]==POLICY["seed"] && PLAN["reasoning_effort"]==POLICY["openai_reasoning_effort"] && PLAN["temperature"]==CONTRACT.config["model_comparison"]["temperature"] || error("Shared generation policy changed")
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function check_artifacts(manifest)
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Pinned input/run artifact changed: $path")
    end
end
function source_artifact(manifest,suffix)
    joinpath(ROOT,only(filter(file->endswith(file["path"],suffix),manifest["artifacts"]))["path"])
end
function prepare_cases(store)
    count_tokens=token_counter(ROOT,joinpath(REPO,PLAN["tokenizer_manifest"]))
    cases=Dict{String,Any}[]
    gemma_synthetic=TOML.parsefile(joinpath(REPO,"sources/gemma-synthetic-v1.toml")); check_artifacts(gemma_synthetic)
    for example in CONTRACT.examples
        id=String(example["id"])
        push!(cases,Dict("case_id"=>"synthetic__"*id,"document_id"=>id,"genre"=>"synthetic_contract_example",
            "group"=>id in CONTRACT.config["prompt_example_ids"] ? "synthetic_in_protocol" : "synthetic_outside_protocol",
            "text"=>String(example["text"]),"expected_fixture"=>example["expected"],
            "gemma_response"=>relpath(source_artifact(gemma_synthetic,"/cases/$id/provider-response.json"),ROOT),
            "gemma_request"=>relpath(source_artifact(gemma_synthetic,"/cases/$id/provider-request.json"),ROOT)))
    end
    for cohort in PLAN["cohorts"]
        selection=TOML.parsefile(joinpath(REPO,cohort["selection_manifest"])); check_artifacts(selection)
        gemma=TOML.parsefile(joinpath(REPO,cohort["gemma_manifest"])); check_artifacts(gemma)
        gemma["cohort_manifest_sha256"]==digest(joinpath(REPO,cohort["selection_manifest"])) || error("Gemma cohort pin changed")
        inputs=jsonlines(joinpath(ROOT,cohort["directory"],"inputs.jsonl"))
        getindex.(inputs,"document_id")==getindex.(selection["selected_documents"],"document_id") || error("Fixed document order changed")
        for doc in inputs
            Set(keys(doc))==Set(["document_id","genre","text"]) || error("Unexpected metadata in model input")
            id=doc["document_id"]
            push!(cases,Dict("case_id"=>cohort["id"]*"__"*id,"document_id"=>id,"genre"=>doc["genre"],"group"=>cohort["id"],
                "text"=>doc["text"],"cohort_directory"=>cohort["directory"],"gemma_manifest"=>cohort["gemma_manifest"],
                "gemma_response"=>relpath(source_artifact(gemma,"/documents/$id/provider-response.json"),ROOT),
                "gemma_request"=>relpath(source_artifact(gemma,"/documents/$id/provider-request.json"),ROOT)))
        end
    end
    for case in cases
        request=render_request(CONTRACT,case["text"];model=PLAN["model"])
        old=JSON3.read(read(joinpath(ROOT,case["gemma_request"]),String),Dict{String,Any})
        merge(request,Dict("model"=>old["model"]))==old || error("Request differs from Gemma beyond model identifier")
        tokens=count_tokens(request["messages"])
        tokens<=PLAN["maximum_preflight_input_tokens"] || error("Whole input exceeds staged Qwen limit; no document may be dropped")
        tokens+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=PLAN["context_tokens"] || error("Whole input/output budget does not fit")
        case["input_tokens"]=tokens
        case["gemma_response_sha256"]=digest(joinpath(ROOT,case["gemma_response"]))
        case["gemma_request_sha256"]=digest(joinpath(ROOT,case["gemma_request"]))
        path=save_json(store,"cases/"*case["case_id"]*"/request",request)
        case["request_path"]=relpath(path,ROOT); case["request_sha256"]=digest(path)
    end
    save_json(store,"fixed-cases",cases)
    prepared=Dict("version"=>PLAN["version"],"status"=>"fixed_before_comparison_inference","created_at_utc"=>string(now(UTC)),
        "case_count"=>length(cases),"synthetic_cases"=>count(c->c["genre"]=="synthetic_contract_example",cases),
        "corpus_documents"=>count(c->c["genre"]!="synthetic_contract_example",cases),"model_calls"=>0,"reserved_input_files_opened"=>0,
        "requests_differ_only_by_model_identifier"=>true,"maximum_input_tokens"=>maximum(c["input_tokens"] for c in cases),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"runtime_manifest_sha256"=>digest(joinpath(REPO,PLAN["runtime_manifest"])),
        "contract"=>contract_fingerprint(CONTRACT),"artifacts"=>artifact_index(store))
    open(io->TOML.print(io,prepared;sorted=true),joinpath(REPO,PLAN["prepared_manifest"]),"w")
    cases
end
function diagnose(case,response,running,elapsed)
    choice=only(response["choices"]); message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output(CONTRACT,output,case["text"])
    loaded=only(filter(m->canonical(m["name"])==canonical(PLAN["model"]),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "context_matches"=>loaded["context_length"]==PLAN["context_tokens"],"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "model_digest_matches"=>loaded["digest"]==RUNTIME["model_alias"]["digest"],
        "token_counts_consistent"=>abs(response["usage"]["prompt_tokens"]-case["input_tokens"])<=PLAN["token_count_tolerance"],
        "full_input_output_budget_fits"=>response["usage"]["prompt_tokens"]+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=PLAN["context_tokens"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    result=Dict{String,Any}("case_id"=>case["case_id"],"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],
        "attempted"=>true,"status"=>status,"validation_issues"=>issues,"runtime_checks"=>checks,"usage"=>response["usage"],
        "wall_seconds"=>elapsed,"running_model"=>loaded,"offline_input_tokens"=>case["input_tokens"],
        "native_minus_offline_tokens"=>response["usage"]["prompt_tokens"]-case["input_tokens"],
        "record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"]))
    if haskey(case,"expected_fixture") && isempty(issues)
        result["fixture_comparison"]=compare_fixture(case["expected_fixture"],output)
    end
    result
end
function main()
    started=now(UTC)
    directory=joinpath(ROOT,PLAN["output_directory"],"runs",Dates.format(started,"yyyymmddTHHMMSS"))
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=PLAN["timeout_seconds"])
    snapshot=joinpath(directory,"configuration"); mkpath(snapshot)
    for path in [CONFIG,PLAN["runtime_manifest"],PLAN["tokenizer_manifest"],PLAN["baseline_manifest"],"src/LocalModelDiagnostics.jl","src/QwenTokenizer.jl","src/SyntheticDiagnostics.jl","scripts/run_qwen_comparison.jl"]
        cp(joinpath(REPO,path),joinpath(snapshot,basename(path)))
    end
    cases=prepare_cases(store)
    initial=sample_gpu(store); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Both GPUs are required")
    tags=api(store,"/api/tags","installed-models")
    model=only(filter(x->canonical(x["name"])==canonical(PLAN["model"]),tags["models"]))
    model["digest"]==RUNTIME["model_alias"]["digest"] || error("Qwen alias pin changed")
    api(store,"/api/version","server-version"); api(store,"/api/show","model-show";payload=Dict("model"=>PLAN["model"]))
    results=Dict{String,Any}[]; failures=String[]; monitoring=Ref(true); healthy=Ref(true)
    monitor=@async while monitoring[]
        try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
        catch error; healthy[]=false; push!(failures,"GPU telemetry: "*sprint(showerror,error)) end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    try
        for (index,case) in enumerate(cases)
            healthy[] || break
            id=case["case_id"]; prefix="cases/"*id
            println("Case $index/$(length(cases)): $(case["group"]) $(case["document_id"]) ($(case["input_tokens"]) offline tokens)"); flush(stdout)
            wall=time()
            try
                request=JSON3.read(read(joinpath(ROOT,case["request_path"]),String),Dict{String,Any})
                digest(joinpath(ROOT,case["request_path"]))==case["request_sha256"] || error("Predeclared request changed")
                response=api(store,"/v1/chat/completions",prefix*"/provider";payload=request)
                running=api(store,"/api/ps",prefix*"/running")
                result=diagnose(case,response,running,time()-wall)
                push!(results,result); save_json(store,prefix*"/diagnostic",result)
                println("  $(result["status"]); $(result["record_count"]) records; $(result["usage"]["completion_tokens"]) output tokens"); flush(stdout)
                if !all(values(result["runtime_checks"]))
                    push!(failures,"$id: runtime-policy mismatch"); break
                end
                healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
            catch error
                detail=sprint(showerror,error)
                result=Dict("case_id"=>id,"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall)
                push!(results,result); save_json(store,prefix*"/diagnostic",result); push!(failures,"$id: $detail")
                println("Stopped: $detail"); flush(stdout); break
            end
        end
    finally
        monitoring[]=false; wait(monitor)
    end
    for case in cases
        any(result->result["case_id"]==case["case_id"],results) && continue
        push!(results,Dict("case_id"=>case["case_id"],"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],"attempted"=>false,"status"=>"not_attempted_after_stop"))
    end
    try api(store,"/api/generate","unload";payload=Dict("model"=>PLAN["model"],"keep_alive"=>0))
    catch error; push!(failures,"Unload: "*sprint(showerror,error)) end
    final=try sample_gpu(store) catch; Dict("gpus"=>Any[]) end
    gpu_ids(final)==gpu_ids(initial) && healthy[] || push!(failures,"GPU inventory or telemetry failure")
    isempty(failures) || capture_logs(store,started)
    save_json(store,"case-results",results)
    groups=[Dict("group"=>group,"genre"=>genre,"cases"=>count(r->r["group"]==group && r["genre"]==genre,results),
        "status_counts"=>Dict(status=>count(r->r["group"]==group && r["genre"]==genre && r["status"]==status,results) for status in sort(unique(r["status"] for r in results)))) for (group,genre) in unique([(r["group"],r["genre"]) for r in results])]
    report=Dict("version"=>PLAN["version"],"status"=>isempty(failures) ? "completed" : "stopped_runtime_failure","started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),
        "run_directory"=>relpath(directory,ROOT),"model"=>model,"contract"=>contract_fingerprint(CONTRACT),"errors"=>failures,"case_results"=>results,"groups"=>groups,
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"prepared_manifest_sha256"=>digest(joinpath(REPO,PLAN["prepared_manifest"])),
        "runtime_manifest_sha256"=>digest(joinpath(REPO,PLAN["runtime_manifest"])),"runner_sha256"=>digest(@__FILE__),
        "model_calls"=>count(r->r["attempted"],results),"reserved_input_files_opened"=>0,"long_input_test_run"=>false,"gpu_inventory_intact"=>gpu_ids(final)==gpu_ids(initial),
        "artifacts"=>artifact_index(store),"limitation"=>"Common-case model sensitivity, not article accuracy, final acceptance, or evidence that consensus is correct. Reference comparisons still require independent link/scope/evidence confirmation.")
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    open(io->TOML.print(io,report;sorted=true),joinpath(directory,"summary.toml"),"w")
    println(JSON3.write(groups)); println("Saved $(PLAN["manifest_path"])")
end
main()
