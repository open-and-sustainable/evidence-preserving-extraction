#!/usr/bin/env julia
# Fix every request of units-prompt-experiment-v3 before any inference. No model call.
# Same documents and order as units-prompt-experiment-v2; reads only its prepared requests,
# never reference values. repeat_baseline requests are byte copies of the v2 baseline requests.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","GemmaTokenizer.jl"))
using .ExtractionContract, .LocalModelDiagnostics, .PromptExperiment
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_units_experiment_v3.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/units-prompt-experiment-v3.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
function main()
    isfile(joinpath(REPO,PLAN["prepared_manifest"])) && error("Preparation already recorded; use a new version")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    base_protocol=render_prompt(contract)
    variant_protocol=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base_protocol)
    compared=TOML.parsefile(joinpath(REPO,PLAN["compared_experiment_configuration"]))
    compared["model"]==PLAN["model"] || error("Model settings differ from the compared experiment")
    compared["baseline_manifest"]==PLAN["baseline_manifest"] || error("Baseline protocol differs from the compared experiment")
    compared["source_run_configuration"]==PLAN["source_run_configuration"] || error("Source cohort differs from the compared experiment")
    prepared=TOML.parsefile(joinpath(REPO,PLAN["compared_experiment_inputs"]))
    prepared["config_sha256"]==digest(joinpath(REPO,PLAN["compared_experiment_configuration"])) || error("Compared experiment configuration changed")
    for file in prepared["artifacts"]
        path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Compared prepared request changed: $path")
    end
    previous=JSON3.read(read(joinpath(ROOT,compared["output_directory"],"prepared","fixed-trials.json"),String),Vector{Dict{String,Any}})
    baselines=sort(filter(t->t["arm"]=="baseline",previous);by=t->t["order"])
    getindex.(baselines,"order")==1:prepared["documents"] || error("Compared experiment order is incomplete")
    count_tokens=GemmaTokenizer.token_counter(ROOT,joinpath(REPO,PLAN["model"]["tokenizer_manifest"]))
    directory=joinpath(ROOT,PLAN["output_directory"],"prepared"); ispath(directory) && error("Prepared requests already exist")
    store=RunStore(ROOT,directory,PLAN["native_base_url"])
    trials=Dict{String,Any}[]
    for old in baselines
        id=old["document_id"]; source=joinpath(ROOT,old["request_path"])
        digest(source)==old["request_sha256"] || error("Compared baseline request changed")
        baseline=JSON3.read(read(source,String),Dict{String,Any})
        baseline["model"]==PLAN["model"]["alias"] || error("Compared baseline uses another model alias")
        requests=Dict("variant"=>replace_protocol(baseline,base_protocol,variant_protocol),"repeat_baseline"=>baseline)
        for arm in PLAN["arms"]
            arm=="repeat_baseline" && old["order"]>PLAN["repeat_documents"] && continue
            tokens=count_tokens(requests[arm]["messages"])
            arm=="repeat_baseline" && tokens!=old["input_tokens"] && error("Repeated baseline token count differs from units-prompt-experiment-v2")
            tokens+policy["output_reserve_tokens"]+policy["safety_margin_tokens"]<=policy["planned_context_tokens"] || error("Input/output budget does not fit")
            path=if arm=="repeat_baseline"
                target=joinpath(directory,"documents",id,"$arm-request.json"); mkpath(dirname(target)); cp(source,target); target
            else
                save_json(store,"documents/$id/$arm-request",requests[arm])
            end
            arm=="repeat_baseline" && digest(path)!=old["request_sha256"] && error("Repeated request is not a byte copy")
            push!(trials,Dict("order"=>old["order"],"document_id"=>id,"arm"=>arm,"input_tokens"=>tokens,
                "full_run_records"=>old["full_run_records"],"request_path"=>relpath(path,ROOT),"request_sha256"=>digest(path),
                "compared_baseline_request_path"=>old["request_path"],"compared_baseline_request_sha256"=>old["request_sha256"]))
        end
    end
    save_json(store,"fixed-trials",trials)
    arms=Dict(arm=>count(t->t["arm"]==arm,trials) for arm in PLAN["arms"])
    report=Dict("version"=>PLAN["version"],"status"=>"all_requests_fixed_before_first_inference","created_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),
        "compared_experiment_config_sha256"=>digest(joinpath(REPO,PLAN["compared_experiment_configuration"])),
        "compared_experiment_inputs_sha256"=>digest(joinpath(REPO,PLAN["compared_experiment_inputs"])),"contract"=>contract_fingerprint(contract),
        "preparer_sha256"=>digest(@__FILE__),"model_alias"=>PLAN["model"]["alias"],"modelfile_sha256"=>digest(joinpath(REPO,PLAN["model"]["modelfile"])),
        "documents"=>length(baselines),"requests"=>length(trials),"requests_per_arm"=>arms,
        "only_extraction_protocol_message_differs_from_compared_baseline"=>true,"repeat_requests_are_byte_copies"=>true,
        "maximum_input_tokens"=>Dict(arm=>maximum(t["input_tokens"] for t in trials if t["arm"]==arm) for arm in PLAN["arms"]),
        "total_input_tokens"=>sum(t["input_tokens"] for t in trials),"model_calls"=>0,"reserved_input_files_opened"=>0,
        "artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["prepared_manifest"]),"w")
    println("Fixed $(length(trials)) requests for $(length(baselines)) documents $(arms); no model called.")
end
main()
