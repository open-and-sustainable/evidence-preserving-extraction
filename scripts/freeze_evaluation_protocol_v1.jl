#!/usr/bin/env julia
# Freeze evaluation-protocol-v1 before any reserved input is opened: copy the declaration, the
# v5 Extraction protocol, the output policy, the Modelfiles and one request preview per model
# into config/baselines/evaluation-protocol-v1, and pin every other file the evaluation depends
# on by SHA-256 in sources/evaluation-protocol-v1-frozen.toml. No model call, no corpus document
# read, no reserved input file opened: the evaluation files are recorded only by the digests
# preparation-v1.1 already holds. Rerunning verifies an existing freeze and changes nothing.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","OutputPolicyV2.jl"))
include(joinpath(@__DIR__,"..","src","EvaluationProtocol.jl"))
using .ExtractionContract, .PromptExperiment, .OutputPolicyV2, .EvaluationProtocol
const REPO=normpath(joinpath(@__DIR__,".."))
const DECLARATION="config/evaluation-protocol-v1.toml"
digest(path)=bytes2hex(open(sha256,path))
entry(path)=Dict("path"=>path,"bytes"=>filesize(joinpath(REPO,path)),"sha256"=>digest(joinpath(REPO,path)))
function main()
    plan=TOML.parsefile(joinpath(REPO,DECLARATION))
    lock_path=plan["freeze_manifest"]; directory=plan["frozen_directory"]
    if isfile(joinpath(REPO,lock_path))
        verify_evaluation_protocol(lock_path)
        println("Verified existing frozen $(plan["version"]); no files were changed.")
        return
    end
    ispath(joinpath(REPO,directory)) && error("Frozen directory already exists without a lock; inspect it before proceeding")
    plan["status"]=="to_freeze" || error("Declaration is not ready to freeze")
    # Everything the freeze pins must already hold before anything is written.
    extraction=plan["extraction"]
    contract=verify_frozen_contract(extraction["baseline_manifest"])
    base=render_prompt(contract)
    text=load_units_protocol(REPO,extraction["variant_manifest"],extraction["variant_configuration"],base)
    load_output_policy_v2(joinpath(REPO,plan["runtime"]["output_policy"]),contract.config["request_policy"])
    preparation=TOML.parsefile(joinpath(REPO,plan["cohort"]["preparation_manifest"]))
    reserved=[only(filter(f->f["path"]==plan["cohort"][k],preparation["derived_files"])) for k in ("inputs","candidate_links")]
    pinned=String[DECLARATION,extraction["baseline_manifest"],extraction["variant_manifest"],extraction["variant_configuration"],
        "src/ExtractionContract.jl","src/ExtractionContractV2.jl","src/PromptExperiment.jl",
        plan["runtime"]["output_policy"],"src/OutputPolicyV2.jl","src/LocalModelDiagnostics.jl","src/EvaluationProtocol.jl",
        plan["cohort"]["preparation_manifest"]]
    for (_,m) in sort(collect(plan["models"]);by=first)
        append!(pinned,[m["modelfile"],m["counter_module"],m["tokenizer_manifest"],m["counter_check_manifest"]])
    end
    c=plan["comparison"]
    append!(pinned,[c["evaluation_configuration"],c["link_config"],c["ranking_config"],c["evidence_checks_config"],c["date_table"],c["region_table"],
        c["reference_implementation"],c["modules"]...,c["data_manifests"]...])
    link=TOML.parsefile(joinpath(REPO,c["link_config"]))
    get(link,"date_rules","")=="v5" && link["date_table"]==c["date_table"] && link["region_table"]==c["region_table"] || error("Link configuration does not use the pinned tables")
    length(unique(pinned))==length(pinned) || error("A file is pinned twice")
    # Copies.
    mkpath(joinpath(REPO,directory))
    frozen_plan=deepcopy(plan); frozen_plan["status"]="frozen"
    protocol_path=joinpath(directory,"protocol.toml"); open(io->TOML.print(io,frozen_plan;sorted=true),joinpath(REPO,protocol_path),"w")
    text_path=joinpath(directory,"extraction-protocol.txt"); write(joinpath(REPO,text_path),text)
    cp(joinpath(REPO,plan["runtime"]["output_policy"]),joinpath(REPO,directory,basename(plan["runtime"]["output_policy"])))
    for (_,m) in plan["models"]; cp(joinpath(REPO,m["modelfile"]),joinpath(REPO,directory,basename(m["modelfile"]))); end
    previews=Dict{String,String}()
    for (model,m) in plan["models"]
        request=replace_protocol(render_request(contract,extraction["preview_source_text"];model=m["alias"]),base,text)
        previews[model]=joinpath(directory,"request-preview-$model.json")
        open(io->JSON3.pretty(io,request),joinpath(REPO,previews[model]),"w")
    end
    copies=[joinpath(directory,n) for n in sort(readdir(joinpath(REPO,directory)))]
    lock=Dict("version"=>plan["version"],"status"=>"frozen","frozen_at_utc"=>string(now(UTC)),"declaration_path"=>DECLARATION,
        "declaration_sha256"=>digest(joinpath(REPO,DECLARATION)),"protocol_path"=>protocol_path,"extraction_protocol_path"=>text_path,
        "extraction_protocol_sha256"=>bytes2hex(sha256(text)),"prompt_version"=>extraction["prompt_version"],"request_previews"=>previews,
        "contract"=>contract_fingerprint(contract),"freezer_sha256"=>digest(@__FILE__),
        "models"=>Dict(k=>Dict("alias"=>m["alias"],"digest"=>m["digest"]) for (k,m) in plan["models"]),
        "reserved_files_by_recorded_digest"=>reserved,"open_before_reserved_inputs"=>plan["open_before_reserved_inputs"],
        "model_calls"=>0,"corpus_documents_read"=>0,"reserved_input_files_opened"=>0,
        "limitation"=>"This freezes the evaluation protocol and checks that it renders as frozen. It measures no model and does not open the evaluation: acceptance targets, the matching and leakage audits and the near-duplicate rule remain open.",
        "files"=>[entry(p) for p in [copies;pinned]])
    open(io->TOML.print(io,lock;sorted=true),joinpath(REPO,lock_path),"w")
    verify_evaluation_protocol(lock_path)
    println("Frozen and verified $(plan["version"]): $(length(copies)) copies, $(length(pinned)) pinned files. No model called; no reserved input opened.")
end
main()
