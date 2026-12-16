#!/usr/bin/env julia
# Freeze the extraction-v2 protocol (event and hazard fields) and its synthetic
# casebook without model calls, in the same form as extraction-baseline-v1, so
# the same frozen-contract checks guard its runs. The v2 validator
# (ExtractionContractV2.jl) is snapshotted too; runners compare it to src/.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","ExtractionContractV2.jl"))
using .ExtractionContract, .ExtractionContractV2
const REPO = normpath(joinpath(@__DIR__,".."))
const FROZEN = "extraction-v2-frozen"
const RELATIVE = joinpath("config","baselines",FROZEN)
const DIRECTORY = joinpath(REPO,RELATIVE)
const LOCK_PATH = joinpath("sources",FROZEN * ".toml")
const PREVIEW_CASE = "named_event"
digest(path) = bytes2hex(open(sha256,path))

function main()
    if isfile(joinpath(REPO,LOCK_PATH))
        verify_frozen_contract(LOCK_PATH)
        println("Verified existing frozen $FROZEN; no files were changed.")
        return
    end
    ispath(DIRECTORY) && error("Frozen directory already exists without a lock; inspect it before proceeding")
    mkpath(DIRECTORY)
    config = TOML.parsefile(joinpath(REPO,"config/extraction-v2.toml"))
    copies = [
        (config["schema_path"], "extraction-v2.schema.json"),
        (config["examples_path"], "contract-cases-v3.json"),
        (config["model_comparison"]["first_model_configuration"], "Gemma.Modelfile"),
        ("src/ExtractionContract.jl", "renderer-validator-snapshot.jl"),
        ("src/ExtractionContractV2.jl", "validator-v2-snapshot.jl"),
        ("Project.toml", "Project.toml"), ("Manifest.toml", "Manifest.toml")]
    for (source,name) in copies
        cp(joinpath(REPO,source),joinpath(DIRECTORY,name))
    end
    schema_version = config["version"]
    config["version"] = FROZEN
    config["schema_version"] = schema_version
    config["status"] = "frozen_baseline"
    config["frozen_role"] = "protocol_variant_compared_with_extraction-baseline-v1"
    delete!(config,"run_status")
    config["schema_path"] = joinpath(RELATIVE,"extraction-v2.schema.json")
    config["examples_path"] = joinpath(RELATIVE,"contract-cases-v3.json")
    config["model_comparison"]["first_model_configuration"] = joinpath(RELATIVE,"Gemma.Modelfile")
    config["validator_v2_snapshot"] = joinpath(RELATIVE,"validator-v2-snapshot.jl")
    config["baseline"] = Dict("id"=>FROZEN, "freeze_manifest"=>LOCK_PATH, "compared_with"=>"sources/extraction-baseline-v1.toml",
        "scope"=>"Synthetic contract cases only; no article or reserved-evaluation run is registered by this freeze.",
        "change_policy"=>"Do not edit frozen files after observing outputs. Create a new version and retain this one for comparisons.",
        "validation_policy"=>"Outputs are checked by the frozen v1 validator and then by validator-v2-snapshot.jl (event and hazard). Runners require src/ExtractionContractV2.jl to equal the snapshot.")
    config_path = joinpath(RELATIVE,"protocol.toml")
    open(io->TOML.print(io,config;sorted=true),joinpath(REPO,config_path),"w")
    contract = load_contract(joinpath(REPO,config_path))
    for example in contract.examples
        issues = validate_output_v2(contract,example["expected"],String(example["text"]))
        isempty(issues) || error("Fixture $(example["id"]) fails the v2 checks: $(join(issues,"; "))")
    end
    protocol_path = joinpath(RELATIVE,"extraction-protocol.txt")
    write(joinpath(REPO,protocol_path),render_prompt(contract))
    case_index = [Dict("id"=>String(example["id"]), "purpose"=>String(example["purpose"]),
                      "in_prompt"=>String(example["id"]) in config["prompt_example_ids"],
                      "origin"=>String(example["origin"])) for example in contract.examples]
    open(io->JSON3.pretty(io,case_index),joinpath(DIRECTORY,"case-index.json"),"w")
    example = only(filter(example->example["id"] == PREVIEW_CASE,contract.examples))
    preview_path = joinpath(RELATIVE,"request-preview.json")
    open(io->JSON3.pretty(io,render_request(contract,String(example["text"]))),joinpath(REPO,preview_path),"w")
    report = Dict("baseline_id"=>FROZEN, "status"=>"frozen", "frozen_at_utc"=>string(now(UTC)),
        "config_path"=>config_path, "protocol_path"=>protocol_path, "request_preview_path"=>preview_path,
        "preview_case_id"=>PREVIEW_CASE, "synthetic_cases"=>length(contract.examples),
        "cases_in_prompt"=>length(config["prompt_example_ids"]),
        "cases_outside_prompt"=>length(contract.examples)-length(config["prompt_example_ids"]),
        "model_calls"=>0, "corpus_documents_read"=>0, "article_acceptance_targets_frozen"=>false,
        "contract"=>contract_fingerprint(contract), "validator_v2_sha256"=>digest(joinpath(DIRECTORY,"validator-v2-snapshot.jl")),
        "changes"=>[config["change"]],
        "limitation"=>"This freezes a protocol variant and validates its synthetic expected fixtures. It does not measure a model, article accuracy or linking.",
        "files"=>[Dict("path"=>joinpath(RELATIVE,name),"bytes"=>filesize(joinpath(DIRECTORY,name)),"sha256"=>digest(joinpath(DIRECTORY,name))) for name in sort(readdir(DIRECTORY))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,LOCK_PATH),"w")
    verify_frozen_contract(LOCK_PATH)
    println("Frozen and verified $FROZEN: $(report["synthetic_cases"]) synthetic cases, $(report["cases_in_prompt"]) in the prompt. No model was called.")
end

main()
