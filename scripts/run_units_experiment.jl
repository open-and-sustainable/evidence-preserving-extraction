#!/usr/bin/env julia
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","SyntheticDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","GemmaTokenizer.jl"))
include(joinpath(@__DIR__,"..","src","QwenTokenizer.jl"))
using .ExtractionContract, .SyntheticDiagnostics, .LocalModelDiagnostics, .PromptExperiment
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/run_units_experiment.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(first(ARGS))
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/units-prompt-experiment-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
isfile(joinpath(REPO,PLAN["manifest_path"])) && error("Experiment already recorded; use a new version for another attempt")
isfile(joinpath(REPO,PLAN["prepared_manifest"])) && error("Preparation already recorded; do not silently resume or overwrite it")
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
const BASE_PROTOCOL=render_prompt(CONTRACT)
const VARIANT_PROTOCOL=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],BASE_PROTOCOL)
const BASE_RUN=TOML.parsefile(joinpath(REPO,PLAN["baseline_comparison_manifest"]))
const BASE_REVIEW=TOML.parsefile(joinpath(REPO,PLAN["baseline_review_manifest"]))
function check_artifacts(manifest)
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Baseline artifact changed: $path")
    end
end
function snapshot_and_prepare(store)
    check_artifacts(BASE_RUN); check_artifacts(BASE_REVIEW)
    for path in (PLAN["review_configuration"],"src/DiagnosticReviewV2.jl","src/ReferenceMatchingV2.jl","src/SyntheticDiagnostics.jl")
        file=only(filter(f->endswith(f["path"],"/configuration/"*basename(path)),BASE_REVIEW["artifacts"]))
        digest(joinpath(REPO,path))==file["sha256"] || error("Review rules changed since the baseline comparison")
    end
    snapshot=joinpath(store.directory,"configuration"); mkpath(snapshot)
    for path in [CONFIG,PLAN["baseline_manifest"],PLAN["baseline_comparison_manifest"],PLAN["baseline_review_manifest"],PLAN["variant_manifest"],PLAN["variant_configuration"],PLAN["review_configuration"],
        "src/PromptExperiment.jl","src/GemmaTokenizer.jl","src/QwenTokenizer.jl","src/LocalModelDiagnostics.jl","src/DiagnosticReviewV2.jl","src/ReferenceMatchingV2.jl","src/SyntheticDiagnostics.jl","scripts/run_units_experiment.jl"]
        target=joinpath(snapshot,path); mkpath(dirname(target)); cp(joinpath(REPO,path),target)
    end
    cases=JSON3.read(read(joinpath(ROOT,BASE_RUN["run_directory"],"fixed-cases.json"),String),Vector{Dict{String,Any}})
    length(cases)==PLAN["case_count"]==length(unique(c["case_id"] for c in cases)) || error("Common cohort changed")
    trials=Dict{String,Any}[]
    for model in PLAN["model_order"]
        specification=PLAN["models"][model]
        cp(joinpath(REPO,specification["tokenizer_manifest"]),joinpath(snapshot,model*"-tokenizer-manifest.toml"))
        counter=model=="gemma" ? GemmaTokenizer.token_counter(ROOT,joinpath(REPO,specification["tokenizer_manifest"])) :
            model=="qwen" ? QwenTokenizer.token_counter(ROOT,joinpath(REPO,specification["tokenizer_manifest"])) : error("Unregistered model")
        for case in cases
            id=case["case_id"]
            old_request_path=joinpath(ROOT,model=="gemma" ? case["gemma_request"] : case["request_path"])
            old_response_path=joinpath(ROOT,model=="gemma" ? case["gemma_response"] : joinpath(BASE_RUN["run_directory"],"cases",id,"provider-response.json"))
            if model=="gemma"
                digest(old_request_path)==case["gemma_request_sha256"] && digest(old_response_path)==case["gemma_response_sha256"] || error("Gemma baseline pair changed")
            else
                digest(old_request_path)==case["request_sha256"] || error("Qwen baseline request changed")
            end
            original=JSON3.read(read(old_request_path,String),Dict{String,Any})
            canonical(original["model"])==canonical(specification["alias"]) || error("Wrong baseline model")
            original==render_request(CONTRACT,case["text"];model=original["model"]) || error("Baseline request differs from frozen protocol or full document")
            request=replace_protocol(original,BASE_PROTOCOL,VARIANT_PROTOCOL)
            tokens=counter(request["messages"])
            tokens<=PLAN["maximum_input_tokens"] || error("A common case exceeds the staged input limit; no case may be excluded")
            tokens+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=POLICY["planned_context_tokens"] || error("Complete input/output budget does not fit")
            prefix="models/$model/cases/$id"
            path=save_json(store,prefix*"/request",request)
            push!(trials,Dict("model"=>model,"case_id"=>id,"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],
                "input_tokens"=>tokens,"request_path"=>relpath(path,ROOT),"request_sha256"=>digest(path),
                "baseline_request_path"=>relpath(old_request_path,ROOT),"baseline_request_sha256"=>digest(old_request_path),
                "baseline_response_path"=>relpath(old_response_path,ROOT),"baseline_response_sha256"=>digest(old_response_path)))
        end
    end
    save_json(store,"fixed-cases",cases); save_json(store,"fixed-trials",trials)
    prepared=Dict("version"=>PLAN["version"],"status"=>"all_requests_fixed_before_first_inference","created_at_utc"=>string(now(UTC)),
        "case_count"=>length(cases),"request_count"=>length(trials),"model_calls"=>0,"reserved_input_files_opened"=>0,
        "only_extraction_protocol_message_changed"=>true,"config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),"baseline_comparison_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_comparison_manifest"])),
        "baseline_review_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_review_manifest"])),
        "maximum_input_tokens"=>Dict(model=>maximum(t["input_tokens"] for t in trials if t["model"]==model) for model in PLAN["model_order"]),
        "artifacts"=>artifact_index(store))
    open(io->TOML.print(io,prepared;sorted=true),joinpath(REPO,PLAN["prepared_manifest"]),"w")
    println("Fixed $(length(trials)) requests; only Extraction protocol content differs. Max inputs: $(prepared["maximum_input_tokens"])"); flush(stdout)
    cases,trials
end
function diagnose(trial,case,response,running,elapsed)
    choice=only(response["choices"]); message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output(CONTRACT,output,case["text"])
    specification=PLAN["models"][trial["model"]]
    loaded=only(filter(m->canonical(m["name"])==canonical(specification["alias"]),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "only_one_model_loaded"=>length(running["models"])==1,
        "context_matches"=>loaded["context_length"]==POLICY["planned_context_tokens"],"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
        "model_digest_matches"=>loaded["digest"]==specification["alias_digest"],
        "token_counts_consistent"=>abs(response["usage"]["prompt_tokens"]-trial["input_tokens"])<=PLAN["token_count_tolerance"],
        "input_output_budget_fits"=>response["usage"]["prompt_tokens"]+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=POLICY["planned_context_tokens"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    result=Dict{String,Any}("model"=>trial["model"],"case_id"=>case["case_id"],"group"=>case["group"],"genre"=>case["genre"],"document_id"=>case["document_id"],
        "attempted"=>true,"status"=>status,"validation_issues"=>issues,"runtime_checks"=>checks,"usage"=>response["usage"],"wall_seconds"=>elapsed,
        "running_model"=>loaded,"offline_input_tokens"=>trial["input_tokens"],"native_minus_offline_tokens"=>response["usage"]["prompt_tokens"]-trial["input_tokens"],
        "record_count"=>isnothing(output) || !haskey(output,"records") || !(output["records"] isa Vector) ? 0 : length(output["records"]))
    if haskey(case,"expected_fixture") && isempty(issues)
        result["fixture_comparison"]=compare_fixture(case["expected_fixture"],output)
    end
    result
end
function main()
    started=now(UTC)
    directory=joinpath(ROOT,PLAN["output_directory"],Dates.format(started,"yyyymmddTHHMMSS"))
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=PLAN["timeout_seconds"])
    save_json(store,"hardware",Dict("observed_at_utc"=>string(now(UTC)),"host_cpu"=>Sys.CPU_NAME,"host_cpu_threads"=>Sys.CPU_THREADS,
        "host_memory_bytes"=>Sys.total_memory(),"gpu_hardware_csv"=>read(`nvidia-smi --query-gpu=index,name,memory.total,driver_version --format=csv`,String)))
    cases,trials=snapshot_and_prepare(store)
    by_case=Dict(c["case_id"]=>c for c in cases)
    initial=sample_gpu(store); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Both GPUs must be healthy")
    version=api(store,"/api/version","server-version")
    version["version"]==PLAN["expected_server_version"] || error("Serving runtime changed since baseline")
    isempty(api(store,"/api/ps","initial-running")["models"]) || error("A model is already loaded; do not interfere with another workload")
    tags=api(store,"/api/tags","installed-models")
    for model in PLAN["model_order"]
        spec=PLAN["models"][model]
        installed=only(filter(x->canonical(x["name"])==canonical(spec["alias"]),tags["models"]))
        installed["digest"]==spec["alias_digest"] || error("Model alias digest changed")
        api(store,"/api/show","models/$model/model-show";payload=Dict("model"=>spec["alias"]))
    end
    results=Dict{String,Any}[]; failures=String[]; monitoring=Ref(true); healthy=Ref(true)
    monitor=@async while monitoring[]
        try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
        catch error; healthy[]=false; push!(failures,"GPU telemetry: "*sprint(showerror,error)) end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    try
        for model in PLAN["model_order"]
            healthy[] && isempty(failures) || break
            selected=filter(t->t["model"]==model,trials)
            for (index,trial) in enumerate(selected)
                healthy[] || break
                id=trial["case_id"]; case=by_case[id]; prefix="models/$model/cases/$id"
                println("$model $index/$(length(selected)): $(case["group"]) $(case["document_id"]) ($(trial["input_tokens"]) input tokens)"); flush(stdout)
                wall=time()
                try
                    path=joinpath(ROOT,trial["request_path"])
                    digest(path)==trial["request_sha256"] || error("Prepared request changed")
                    request=JSON3.read(read(path,String),Dict{String,Any})
                    response=api(store,"/v1/chat/completions",prefix*"/provider";payload=request)
                    running=api(store,"/api/ps",prefix*"/running")
                    result=diagnose(trial,case,response,running,time()-wall)
                    push!(results,result); save_json(store,prefix*"/diagnostic",result)
                    println("  $(result["status"]); $(result["record_count"]) records, $(result["usage"]["completion_tokens"]) output tokens"); flush(stdout)
                    if !all(values(result["runtime_checks"]))
                        push!(failures,"$model/$id: runtime-policy mismatch"); break
                    end
                    try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
                    catch error; healthy[]=false; push!(failures,"GPU sample: "*sprint(showerror,error)) end
                catch error
                    detail=sprint(showerror,error)
                    result=Dict("model"=>model,"case_id"=>id,"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],
                        "attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall)
                    push!(results,result); save_json(store,prefix*"/diagnostic",result); push!(failures,"$model/$id: $detail")
                    println("Stopped: $detail"); flush(stdout); break
                end
            end
            try
                api(store,"/api/generate","models/$model/unload";payload=Dict("model"=>PLAN["models"][model]["alias"],"keep_alive"=>0))
                remaining=api(store,"/api/ps","models/$model/after-unload")
                isempty(remaining["models"]) || push!(failures,"A model remains loaded after $model cleanup")
                healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
            catch error
                healthy[]=false; push!(failures,"Cleanup $model: "*sprint(showerror,error))
            end
            save_json(store,"models/$model/case-results",filter(r->r["model"]==model,results))
        end
    finally
        monitoring[]=false; wait(monitor)
    end
    for trial in trials
        any(r->r["case_id"]==trial["case_id"] && r["model"]==trial["model"],results) && continue
        push!(results,Dict("model"=>trial["model"],"case_id"=>trial["case_id"],"document_id"=>trial["document_id"],"group"=>trial["group"],"genre"=>trial["genre"],
            "attempted"=>false,"status"=>"not_attempted_after_stop"))
    end
    final=try sample_gpu(store) catch; Dict("gpus"=>Any[]) end
    healthy[] && gpu_ids(final)==gpu_ids(initial) || push!(failures,"GPU inventory or telemetry failure")
    isempty(failures) || capture_logs(store,started)
    save_json(store,"case-results",results)
    groups=[Dict("model"=>model,"group"=>group,"genre"=>genre,"cases"=>count(r->r["model"]==model && r["group"]==group && r["genre"]==genre,results),
        "status_counts"=>Dict(status=>count(r->r["model"]==model && r["group"]==group && r["genre"]==genre && r["status"]==status,results) for status in sort(unique(r["status"] for r in results))))
        for (model,group,genre) in unique([(r["model"],r["group"],r["genre"]) for r in results])]
    report=Dict("version"=>PLAN["version"],"status"=>isempty(failures) ? "completed" : "stopped_runtime_failure","started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),
        "run_directory"=>relpath(directory,ROOT),"prompt_version"=>"prompt-v3-units","config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "prepared_manifest_sha256"=>digest(joinpath(REPO,PLAN["prepared_manifest"])),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),
        "base_contract"=>contract_fingerprint(CONTRACT),"runner_sha256"=>digest(@__FILE__),"case_results"=>results,"groups"=>groups,"errors"=>failures,
        "model_calls"=>count(r->r["attempted"],results),"reserved_input_files_opened"=>0,"long_input_test_run"=>false,"gpu_inventory_intact"=>gpu_ids(final)==gpu_ids(initial),
        "artifacts"=>artifact_index(store),"limitation"=>"Controlled development prompt experiment only. Check removal of unit errors against retained supported impacts, financial expressions, other fields and new evidence issues. No article accuracy or acceptance claim without confirmed reference links.")
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    open(io->TOML.print(io,report;sorted=true),joinpath(directory,"summary.toml"),"w")
    println(JSON3.write(groups)); println("Saved $(PLAN["manifest_path"])")
end
main()
