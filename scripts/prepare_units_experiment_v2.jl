#!/usr/bin/env julia
# Fix every request of units-prompt-experiment-v2 before any inference. No model call.
# Selection reads only Gemma's own full-run outputs (records or none), never reference values.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","GemmaTokenizer.jl"))
using .ExtractionContract, .LocalModelDiagnostics, .PromptExperiment
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_units_experiment_v2.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/units-prompt-experiment-v2.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function main()
    isfile(joinpath(REPO,PLAN["prepared_manifest"])) && error("Preparation already recorded; use a new version")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    base_protocol=render_prompt(contract)
    variant_protocol=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base_protocol)
    source_plan=TOML.parsefile(joinpath(REPO,PLAN["source_run_configuration"]))
    source_run=TOML.parsefile(joinpath(REPO,PLAN["source_run_manifest"]))
    source_run["status"]=="completed" || error("Source run is not complete")
    pinned=Dict(a["path"]=>a for a in source_run["artifacts"])
    function verified(path)
        file=pinned[path]; full=joinpath(ROOT,path)
        filesize(full)==file["bytes"] && digest(full)==file["sha256"] || error("Source run artifact changed: $path")
        full
    end
    cohort=TOML.parsefile(joinpath(REPO,source_plan["selection_manifest"]))
    for file in cohort["artifacts"]
        full=joinpath(ROOT,file["path"]); filesize(full)==file["bytes"] && digest(full)==file["sha256"] || error("Fixed cohort changed")
    end
    inputs=jsonlines(joinpath(ROOT,source_plan["cohort_directory"],"inputs.jsonl"))
    sidecars=Dict(s["document_id"]=>s for s in jsonlines(joinpath(ROOT,source_plan["cohort_directory"],"sidecars.jsonl")))
    alias=PLAN["model"]["alias"]
    rows=map(inputs) do input
        id=input["document_id"]; prefix=joinpath(source_run["run_directory"],"documents",id)
        response=JSON3.read(read(verified(joinpath(prefix,"provider-response.json")),String),Dict{String,Any})
        records=length(JSON3.read(only(response["choices"])["message"]["content"],Dict{String,Any})["records"])
        original=JSON3.read(read(verified(joinpath(prefix,"request.json")),String),Dict{String,Any})
        original==render_request(contract,input["text"];model=original["model"]) || error("Full-run request differs from the frozen protocol")
        (; id, input, records, original, prefix, key=bytes2hex(sha256(PLAN["order_salt"]*"\0"*id)))
    end
    with_records=filter(r->r.records>0,rows)
    without=first(sort(filter(r->r.records==0,rows);by=r->r.key),PLAN["documents_without_records"])
    selected=sort(vcat(with_records,without);by=r->r.key)
    count_tokens=GemmaTokenizer.token_counter(ROOT,joinpath(REPO,PLAN["model"]["tokenizer_manifest"]))
    directory=joinpath(ROOT,PLAN["output_directory"],"prepared"); ispath(directory) && error("Prepared requests already exist")
    store=RunStore(ROOT,directory,PLAN["native_base_url"])
    trials=Dict{String,Any}[]
    for (order,row) in enumerate(selected)
        baseline=render_request(contract,row.input["text"];model=alias)
        restored=deepcopy(baseline); restored["model"]=row.original["model"]
        restored==row.original || error("Baseline arm differs from the full run beyond the model alias")
        requests=Dict("baseline"=>baseline,"variant"=>replace_protocol(baseline,base_protocol,variant_protocol))
        for arm in PLAN["arms"]
            tokens=count_tokens(requests[arm]["messages"])
            arm=="baseline" && tokens!=sidecars[row.id]["input_tokens"] && error("Baseline token count differs from the full run")
            tokens+policy["output_reserve_tokens"]+policy["safety_margin_tokens"]<=policy["planned_context_tokens"] || error("Input/output budget does not fit")
            path=save_json(store,"documents/$(row.id)/$arm-request",requests[arm])
            push!(trials,Dict("order"=>order,"document_id"=>row.id,"arm"=>arm,"input_tokens"=>tokens,
                "full_run_records"=>row.records,"request_path"=>relpath(path,ROOT),"request_sha256"=>digest(path),
                "full_run_response_path"=>joinpath(row.prefix,"provider-response.json"),
                "full_run_response_sha256"=>pinned[joinpath(row.prefix,"provider-response.json")]["sha256"]))
        end
    end
    save_json(store,"fixed-trials",trials)
    report=Dict("version"=>PLAN["version"],"status"=>"all_requests_fixed_before_first_inference","created_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),
        "source_run_manifest_sha256"=>digest(joinpath(REPO,PLAN["source_run_manifest"])),"contract"=>contract_fingerprint(contract),
        "preparer_sha256"=>digest(@__FILE__),"model_alias"=>alias,"modelfile_sha256"=>digest(joinpath(REPO,PLAN["model"]["modelfile"])),
        "documents"=>length(selected),"documents_with_full_run_records"=>length(with_records),"documents_without_full_run_records"=>length(without),
        "requests"=>length(trials),"only_extraction_protocol_message_differs_between_arms"=>true,
        "maximum_input_tokens"=>Dict(arm=>maximum(t["input_tokens"] for t in trials if t["arm"]==arm) for arm in PLAN["arms"]),
        "total_input_tokens"=>sum(t["input_tokens"] for t in trials),"model_calls"=>0,"reserved_input_files_opened"=>0,
        "artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["prepared_manifest"]),"w")
    println("Fixed $(length(trials)) requests for $(length(selected)) documents ($(length(with_records)) with records, $(length(without)) without); no model called.")
end
main()
