#!/usr/bin/env julia
# Freeze the protocol and its synthetic diagnostic casebook without model calls.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract
const REPO = normpath(joinpath(@__DIR__,".."))
const BASELINE = "extraction-baseline-v1"
const RELATIVE = joinpath("config","baselines",BASELINE)
const DIRECTORY = joinpath(REPO,RELATIVE)
const LOCK_PATH = joinpath("sources",BASELINE * ".toml")
digest(path) = bytes2hex(open(sha256,path))

function main()
    if isfile(joinpath(REPO,LOCK_PATH))
        verify_frozen_contract(LOCK_PATH)
        println("Verified existing frozen baseline; no files were changed.")
        return
    end
    ispath(DIRECTORY) && error("Baseline directory already exists without a lock; inspect it before proceeding")
    mkpath(DIRECTORY)
    config = TOML.parsefile(joinpath(REPO,"config/extraction-v1.toml"))
    copies = [
        (config["schema_path"], "extraction-v1.schema.json"),
        (config["examples_path"], "contract-cases-v2.json"),
        (config["model_comparison"]["first_model_configuration"], "Gemma.Modelfile"),
        ("sources/model-load-after-reboot-2026-11-02.toml", "gemma-model-observation.toml"),
        ("sources/qwen3.8-27b-q8-2026-11-02.toml", "qwen-download-observation.toml"),
        ("config/scoring-v1.toml", "comparison-rules.toml"),
        ("src/ExtractionContract.jl", "renderer-validator-snapshot.jl"),
        ("Project.toml", "Project.toml"), ("Manifest.toml", "Manifest.toml")]
    for (source,name) in copies
        cp(joinpath(REPO,source),joinpath(DIRECTORY,name))
    end
    schema_version = get(config,"schema_version",config["version"])
    config["version"] = BASELINE
    config["schema_version"] = schema_version
    config["status"] = "frozen_baseline"
    config["schema_path"] = joinpath(RELATIVE,"extraction-v1.schema.json")
    config["examples_path"] = joinpath(RELATIVE,"contract-cases-v2.json")
    config["model_comparison"]["first_model_configuration"] = joinpath(RELATIVE,"Gemma.Modelfile")
    gemma = TOML.parsefile(joinpath(DIRECTORY,"gemma-model-observation.toml"))
    qwen = TOML.parsefile(joinpath(DIRECTORY,"qwen-download-observation.toml"))
    config["model_pins"] = Dict(
        "gemma_base_digest"=>gemma["base_model"]["digest"],
        "gemma_alias_digest"=>gemma["model_alias"]["digest"],
        "qwen_expected_base_digest"=>qwen["expected_model_digest"],
        "policy"=>"Verify installed digests before each model run. The Qwen pin identifies the selected download; its runtime has not been validated.")
    config["baseline"] = Dict("id"=>BASELINE, "freeze_manifest"=>LOCK_PATH,
        "scope"=>"First short synthetic contract diagnostics; no article or reserved-evaluation run is registered by this freeze.",
        "comparison_rules_snapshot"=>joinpath(RELATIVE,"comparison-rules.toml"),
        "change_policy"=>"Do not edit frozen files after observing outputs. Create a new baseline/variant and retain this baseline for comparisons.",
        "runtime_policy"=>"Short-request loading was verified after reboot. Long-input stability remains unresolved; a larger numerical comparison is not authorised by a successful synthetic diagnostic.",
        "case_reporting"=>"Report the three cases already in the prompt separately from the twelve other synthetic diagnostic cases. Neither group measures article extraction accuracy.")
    config_path = joinpath(RELATIVE,"protocol.toml")
    open(io->TOML.print(io,config;sorted=true),joinpath(REPO,config_path),"w")
    contract = load_contract(joinpath(REPO,config_path))
    all(isempty(validate_output(contract,example["expected"],String(example["text"]))) for example in contract.examples) || error("A corrected fixture is structurally invalid")
    protocol_path = joinpath(RELATIVE,"extraction-protocol.txt")
    write(joinpath(REPO,protocol_path),render_prompt(contract))
    case_index = [Dict("id"=>String(example["id"]), "purpose"=>String(example["purpose"]),
                      "in_prompt"=>String(example["id"]) in config["prompt_example_ids"],
                      "origin"=>String(example["origin"])) for example in contract.examples]
    open(io->JSON3.pretty(io,case_index),joinpath(DIRECTORY,"case-index.json"),"w")
    example = only(filter(example->example["id"] == "lower_bound_and_money",contract.examples))
    preview_path = joinpath(RELATIVE,"request-preview.json")
    open(io->JSON3.pretty(io,render_request(contract,String(example["text"]))),joinpath(REPO,preview_path),"w")
    model_pin_fields = config["model_pins"]
    report = Dict("baseline_id"=>BASELINE, "status"=>"frozen", "frozen_at_utc"=>string(now(UTC)),
        "config_path"=>config_path, "protocol_path"=>protocol_path, "request_preview_path"=>preview_path,
        "preview_case_id"=>String(example["id"]), "synthetic_cases"=>length(contract.examples),
        "cases_in_prompt"=>length(config["prompt_example_ids"]),
        "cases_outside_prompt"=>length(contract.examples)-length(config["prompt_example_ids"]),
        "model_calls"=>0, "corpus_documents_read"=>0, "article_acceptance_targets_frozen"=>false,
        "contract"=>contract_fingerprint(contract), "model_pins"=>model_pin_fields,
        "changes"=>[
            "Add a supported weather-connection rule and make the falling-branches example explicitly storm-related.",
            "Specify that the zero-injury statement concerns survivors, alongside the reported deaths.",
            "Make the causal weather link explicit for the indirect-loss and closure examples.",
            "Preserve explicitly asserted direct and indirect impact types qualitatively while leaving the combined monetary total unallocated.",
            "Use the Source text label and declare seed, structured-output and request-timeout settings before the first extraction test."],
        "limitation"=>"This freezes a baseline and validates synthetic expected fixtures. It does not measure a model, article accuracy, comparison eligibility or long-input runtime stability.",
        "files"=>[Dict("path"=>joinpath(RELATIVE,name),"bytes"=>filesize(joinpath(DIRECTORY,name)),"sha256"=>digest(joinpath(DIRECTORY,name))) for name in sort(readdir(DIRECTORY))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,LOCK_PATH),"w")
    verify_frozen_contract(LOCK_PATH)
    println("Frozen and verified $BASELINE: $(report["synthetic_cases"]) synthetic cases, $(report["cases_in_prompt"]) in the prompt, $(report["cases_outside_prompt"]) outside it. No model was called.")
end

main()
