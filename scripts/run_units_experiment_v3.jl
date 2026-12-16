#!/usr/bin/env julia
# Run units-prompt-experiment-v3: Gemma on one GPU plus CPU, using only the requests fixed
# by prepare_units_experiment_v3.jl. Requires the model digest and runtime placement recorded
# by units-prompt-experiment-v2, whose outputs are reused for comparison.
# Stops on any runtime failure; --resume explicitly continues the latest run and reruns
# only requests without an admissible diagnostic, moving their earlier files to superseded/.
using Dates, JSON3, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
using .ExtractionContract, .LocalModelDiagnostics
const RESUME="--resume" in ARGS
const POSITIONAL=filter(!=("--resume"),ARGS)
length(POSITIONAL)==1 || error("Usage: julia --project=. scripts/run_units_experiment_v3.jl DATA_ROOT [--resume]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(POSITIONAL))
const CONFIG="config/units-prompt-experiment-v3.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const MANIFEST=joinpath(REPO,PLAN["manifest_path"])
isfile(MANIFEST) && !RESUME && error("Experiment already recorded; use --resume to continue it explicitly")
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
const PREPARED=TOML.parsefile(joinpath(REPO,PLAN["prepared_manifest"]))
PREPARED["config_sha256"]==digest(joinpath(REPO,CONFIG)) || error("Experiment configuration changed after preparation")
PREPARED["modelfile_sha256"]==digest(joinpath(REPO,PLAN["model"]["modelfile"])) || error("Modelfile changed after preparation")
for file in PREPARED["artifacts"]
    path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Prepared request changed: $path")
end
const COMPARED=TOML.parsefile(joinpath(REPO,PLAN["compared_experiment_manifest"]))
get(COMPARED,"status","")=="completed" || error("units-prompt-experiment-v2 is not recorded as completed; run scripts/run_units_experiment_v2.sh --resume first")
COMPARED["config_sha256"]==digest(joinpath(REPO,PLAN["compared_experiment_configuration"])) || error("Compared experiment configuration changed")
for file in COMPARED["artifacts"]
    path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Compared run output changed: $path")
end
length(COMPARED["placements_size_vram_and_size"])==1 || error("units-prompt-experiment-v2 recorded more than one placement")
const EXPECTED_PLACEMENT=Tuple{Int,Int}(Tuple(only(COMPARED["placements_size_vram_and_size"])))
const TRIALS=JSON3.read(read(joinpath(ROOT,PLAN["output_directory"],"prepared","fixed-trials.json"),String),Vector{Dict{String,Any}})
const SOURCE=TOML.parsefile(joinpath(REPO,PLAN["source_run_configuration"]))
const TEXTS=Dict(r["document_id"]=>r["text"] for r in (JSON3.read(l,Dict{String,Any}) for l in eachline(joinpath(ROOT,SOURCE["cohort_directory"],"inputs.jsonl"))))
const ALIAS=PLAN["model"]["alias"]
const ADMISSIBLE=("structurally_admissible","structural_or_evidence_issue")
normalised(parameters)=Set(join(split(line)," ") for line in split(parameters,'\n') if !isempty(strip(line)))
weights(show)=join(sort(filter(l->any(k->startswith(l,k),("FROM ","TEMPLATE ","RENDERER ","PARSER ")),split(show["modelfile"],'\n'))),'\n')
gib(bytes)=round(bytes/2^30;digits=1)
function run_directory()
    base=joinpath(ROOT,PLAN["output_directory"],"runs")
    if RESUME
        existing=isdir(base) ? sort(readdir(base)) : String[]
        isempty(existing) && error("Nothing to resume")
        return joinpath(base,last(existing))
    end
    joinpath(base,Dates.format(now(UTC),"yyyymmddTHHMMSS"))
end
function check_model(store,stamp)
    tags=api(store,"/api/tags","installed-models-"*stamp)
    installed=only(filter(m->canonical(m["name"])==canonical(ALIAS),tags["models"]))
    installed["digest"]==COMPARED["model_digest"] || error("Offload alias differs from the one used by units-prompt-experiment-v2")
    reference=only(filter(m->canonical(m["name"])==canonical(PLAN["model"]["reference_alias"]),tags["models"]))
    reference["digest"]==PLAN["model"]["reference_alias_digest"] || error("Two-GPU reference alias changed")
    shown=api(store,"/api/show","model-show-"*stamp;payload=Dict("model"=>ALIAS))
    shown_reference=api(store,"/api/show","reference-model-show-"*stamp;payload=Dict("model"=>PLAN["model"]["reference_alias"]))
    weights(shown)==weights(shown_reference) || error("Offload alias does not use the same weights as the two-GPU alias")
    expected=setdiff(normalised(shown_reference["parameters"]),Set(["num_gpu 999"]))
    normalised(shown["parameters"])==expected || error("Offload alias parameters differ from the two-GPU alias beyond num_gpu")
    pin=joinpath(store.directory,"model-pin.json")
    isfile(pin) ? JSON3.read(read(pin,String))["digest"]==installed["digest"] || error("Offload alias changed since the run started") :
        save_json(store,"model-pin",Dict("alias"=>ALIAS,"digest"=>installed["digest"],"weights"=>weights(shown),"pinned_at_utc"=>string(now(UTC))))
    installed["digest"]
end
# Load the model without generating, so a placement that differs from v2 stops the run before any inference.
function check_placement(store,stamp)
    api(store,"/api/generate","load-"*stamp;payload=Dict("model"=>ALIAS,"prompt"=>"","keep_alive"=>"30m"))
    loaded=only(filter(m->canonical(m["name"])==canonical(ALIAS),api(store,"/api/ps","loaded-"*stamp)["models"]))
    observed=(loaded["size_vram"],loaded["size"])
    observed==EXPECTED_PLACEMENT && return true
    println("Stopped: Ollama put $(gib(observed[1])) of $(gib(observed[2])) GiB on the GPU; units-prompt-experiment-v2 had $(gib(EXPECTED_PLACEMENT[1])) of $(gib(EXPECTED_PLACEMENT[2])) GiB. Close other programs using the GPU, then rerun with --resume.")
    false
end
function supersede(directory,prefix,stamp)
    folder=joinpath(directory,dirname(prefix)); isdir(folder) || return
    for name in filter(n->startswith(n,basename(prefix)*"-"),readdir(folder))
        target=joinpath(directory,"superseded",stamp,dirname(prefix),name); mkpath(dirname(target)); mv(joinpath(folder,name),target)
    end
end
function diagnose(trial,response,running,elapsed,model_digest)
    choice=only(response["choices"]); message=choice["message"]
    output=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
    issues=isnothing(output) ? ["Response content is not JSON"] : validate_output(CONTRACT,output,TEXTS[trial["document_id"]])
    loaded=only(filter(m->canonical(m["name"])==canonical(ALIAS),running["models"]))
    reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
    checks=Dict("finished_normally"=>choice["finish_reason"]=="stop","thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
        "only_one_model_loaded"=>length(running["models"])==1,"context_matches"=>loaded["context_length"]==POLICY["planned_context_tokens"],
        "placement_matches_compared_run"=>(loaded["size_vram"],loaded["size"])==EXPECTED_PLACEMENT,"model_digest_matches"=>loaded["digest"]==model_digest,
        "token_counts_consistent"=>abs(response["usage"]["prompt_tokens"]-trial["input_tokens"])<=PLAN["token_count_tolerance"])
    status=!all(values(checks)) ? "runtime_protocol_issue" : isempty(issues) ? "structurally_admissible" : "structural_or_evidence_issue"
    Dict{String,Any}("document_id"=>trial["document_id"],"arm"=>trial["arm"],"order"=>trial["order"],"attempted"=>true,"status"=>status,
        "validation_issues"=>issues,"runtime_checks"=>checks,"usage"=>response["usage"],"wall_seconds"=>elapsed,
        "size_vram"=>loaded["size_vram"],"size"=>loaded["size"],"offline_input_tokens"=>trial["input_tokens"],
        "record_count"=>isnothing(output) || !haskey(output,"records") ? 0 : length(output["records"]))
end
function main()
    started=now(UTC); stamp=Dates.format(started,"yyyymmddTHHMMSS"); directory=run_directory()
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=PLAN["timeout_seconds"])
    snapshot=joinpath(directory,"configuration",stamp); mkpath(snapshot)
    for path in [CONFIG,PLAN["prepared_manifest"],PLAN["variant_manifest"],PLAN["variant_configuration"],PLAN["baseline_manifest"],PLAN["model"]["modelfile"],
        PLAN["compared_experiment_manifest"],"src/LocalModelDiagnostics.jl","scripts/run_units_experiment_v3.jl"]
        target=joinpath(snapshot,path); mkpath(dirname(target)); cp(joinpath(REPO,path),target)
    end
    save_json(store,"hardware-"*stamp,Dict("observed_at_utc"=>string(now(UTC)),"host_cpu"=>Sys.CPU_NAME,"host_cpu_threads"=>Sys.CPU_THREADS,
        "host_memory_bytes"=>Sys.total_memory(),"gpu_hardware_csv"=>read(`nvidia-smi --query-gpu=index,name,memory.total,driver_version --format=csv`,String)))
    initial=sample_gpu(store); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Expected exactly $(PLAN["required_gpu_count"]) GPU")
    api(store,"/api/version","server-version-"*stamp)
    isempty(api(store,"/api/ps","initial-running-"*stamp)["models"]) || error("A model is already loaded; do not interfere with another workload")
    model_digest=check_model(store,stamp)
    failures=String[]
    if check_placement(store,stamp)
        monitoring=Ref(true); healthy=Ref(true)
        monitor=@async while monitoring[]
            try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
            catch error; healthy[]=false; push!(failures,"GPU telemetry: "*sprint(showerror,error)) end
            sleep(PLAN["telemetry_interval_seconds"])
        end
        try
            for trial in TRIALS
                healthy[] || (push!(failures,"GPU inventory changed"); break)
                id=trial["document_id"]; arm=trial["arm"]; prefix="documents/$id/$arm"
                saved=joinpath(directory,prefix*"-diagnostic.json")
                isfile(saved) && JSON3.read(read(saved,String),Dict{String,Any})["status"] in ADMISSIBLE && continue
                supersede(directory,prefix,stamp)
                println("$(trial["order"])/$(PREPARED["documents"]) $arm: $id ($(trial["input_tokens"]) tokens)"); flush(stdout)
                wall=time()
                try
                    path=joinpath(ROOT,trial["request_path"])
                    digest(path)==trial["request_sha256"] || error("Prepared request changed")
                    request=JSON3.read(read(path,String),Dict{String,Any})
                    response=api(store,"/v1/chat/completions",prefix*"-provider";payload=request)
                    running=api(store,"/api/ps",prefix*"-running")
                    result=diagnose(trial,response,running,time()-wall,model_digest)
                    save_json(store,prefix*"-diagnostic",result)
                    println("  $(result["status"]); $(result["record_count"]) records; $(round(Int,result["wall_seconds"])) s"); flush(stdout)
                    all(values(result["runtime_checks"])) || (push!(failures,"$id/$arm: runtime-policy mismatch $(filter(p->!last(p),result["runtime_checks"]))"); break)
                catch error
                    detail=sprint(showerror,error)
                    save_json(store,prefix*"-diagnostic",Dict("document_id"=>id,"arm"=>arm,"order"=>trial["order"],"attempted"=>true,"status"=>"run_failure","error"=>detail,"wall_seconds"=>time()-wall))
                    push!(failures,"$id/$arm: $detail"); println("Stopped: $detail"); flush(stdout); break
                end
            end
        finally
            monitoring[]=false; wait(monitor)
        end
    else
        push!(failures,"Placement differs from units-prompt-experiment-v2")
    end
    try api(store,"/api/generate","unload-"*stamp;payload=Dict("model"=>ALIAS,"keep_alive"=>0))
    catch error; push!(failures,"Unload: "*sprint(showerror,error)) end
    final=try sample_gpu(store) catch; Dict("gpus"=>Any[]) end
    gpu_ids(final)==gpu_ids(initial) || push!(failures,"GPU inventory changed")
    isempty(failures) || capture_logs(store,started)
    results=map(TRIALS) do trial
        path=joinpath(directory,"documents",trial["document_id"],trial["arm"]*"-diagnostic.json")
        isfile(path) ? JSON3.read(read(path,String),Dict{String,Any}) :
            Dict{String,Any}("document_id"=>trial["document_id"],"arm"=>trial["arm"],"order"=>trial["order"],"attempted"=>false,"status"=>"not_attempted")
    end
    counts=Dict(arm=>Dict(s=>count(r->r["arm"]==arm && r["status"]==s,results) for s in unique(r["status"] for r in results)) for arm in PLAN["arms"])
    complete=count(o->all(r->r["order"]!=o || r["status"] in ADMISSIBLE,results),unique(t["order"] for t in TRIALS))
    report=Dict("version"=>PLAN["version"],"status"=>isempty(failures) && all(r->r["status"] in ADMISSIBLE,results) ? "completed" : "stopped_or_incomplete",
        "last_session_started_at_utc"=>string(started),"finished_at_utc"=>string(now(UTC)),"resumed"=>RESUME,"run_directory"=>relpath(directory,ROOT),
        "model_alias"=>ALIAS,"model_digest"=>model_digest,"expected_placement_size_vram_and_size"=>collect(EXPECTED_PLACEMENT),
        "placements_size_vram_and_size"=>unique([[r["size_vram"],r["size"]] for r in results if haskey(r,"size_vram")]),"contract"=>contract_fingerprint(CONTRACT),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"prepared_manifest_sha256"=>digest(joinpath(REPO,PLAN["prepared_manifest"])),
        "compared_experiment_manifest_sha256"=>digest(joinpath(REPO,PLAN["compared_experiment_manifest"])),
        "runner_sha256"=>digest(@__FILE__),"requests"=>length(results),"complete_documents"=>complete,"status_counts"=>counts,"errors"=>failures,
        "model_calls"=>count(r->r["attempted"],results),"reserved_input_files_opened"=>0,"request_results"=>results,"artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),MANIFEST,"w")
    println(JSON3.write(counts)); println("Complete documents: $complete. Saved $(PLAN["manifest_path"])")
end
main()
