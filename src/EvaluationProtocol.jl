"""
Verification of a frozen evaluation protocol (evaluation-protocol-v1): every pinned and copied
file is unchanged, the frozen extraction contract and its v5 Extraction protocol still render
as frozen, the output policy loads against the frozen request policy, each model's token
counter is the one its check found exact, and the request previews still render. Reads no
corpus document. Include after ExtractionContract.jl, PromptExperiment.jl and OutputPolicyV2.jl.
"""
module EvaluationProtocol
using JSON3, SHA, TOML
using ..ExtractionContract, ..PromptExperiment, ..OutputPolicyV2
export verify_evaluation_protocol, render_evaluation_request

const REPO = normpath(joinpath(@__DIR__, ".."))
digest(path) = bytes2hex(open(sha256, path))

"""The frozen request for a whole document: the extraction-v2 request with only the Extraction protocol replaced."""
render_evaluation_request(frozen, text, model) =
    replace_protocol(render_request(frozen.contract, text; model=frozen.protocol["models"][model]["alias"]), frozen.base_protocol, frozen.extraction_protocol)

function verify_evaluation_protocol(lock_path)
    lock = TOML.parsefile(joinpath(REPO, lock_path))
    lock["status"] == "frozen" || error("Evaluation protocol is not frozen")
    for file in lock["files"]
        path = joinpath(REPO, file["path"])
        isfile(path) && filesize(path) == file["bytes"] && digest(path) == file["sha256"] || error("Frozen or pinned file changed: $(file["path"])")
    end
    protocol = TOML.parsefile(joinpath(REPO, lock["protocol_path"]))
    protocol["status"] == "frozen" && protocol["version"] == lock["version"] || error("Frozen declaration differs from its lock")
    extraction = protocol["extraction"]
    contract = verify_frozen_contract(extraction["baseline_manifest"])
    contract_fingerprint(contract) == lock["contract"] || error("Frozen contract differs from the lock")
    digest(joinpath(REPO, "src/ExtractionContractV2.jl")) == digest(joinpath(REPO, contract.config["validator_v2_snapshot"])) ||
        error("v2 validator differs from its frozen snapshot")
    base = render_prompt(contract)
    text = load_units_protocol(REPO, extraction["variant_manifest"], extraction["variant_configuration"], base)
    text == read(joinpath(REPO, lock["extraction_protocol_path"]), String) || error("Extraction protocol differs from its frozen copy")
    bytes2hex(sha256(text)) == lock["extraction_protocol_sha256"] || error("Extraction protocol digest changed")
    request_policy = contract.config["request_policy"]
    output = load_output_policy_v2(joinpath(REPO, protocol["runtime"]["output_policy"]), request_policy)
    for (model, settings) in protocol["models"]
        check = TOML.parsefile(joinpath(REPO, settings["counter_check_manifest"]))
        check["status"] == "exact_on_every_request" && isempty(check["mismatches"]) && check["requests_checked"] > 0 ||
            error("The $model token counter was not exact on its check")
        check["counter_module_sha256"] == digest(joinpath(REPO, settings["counter_module"])) || error("The $model token counter changed after its check")
        check["tokenizer_manifest_sha256"] == digest(joinpath(REPO, settings["tokenizer_manifest"])) || error("The $model tokenizer manifest changed after its check")
        occursin(Regex("(?m)^PARAMETER num_ctx $(request_policy["planned_context_tokens"])\$"), read(joinpath(REPO, settings["modelfile"]), String)) ||
            error("The $model Modelfile does not serve the planned context")
    end
    frozen = (protocol=protocol, contract=contract, base_protocol=base, extraction_protocol=text, output_policy=output, request_policy=request_policy)
    for (model, path) in lock["request_previews"]
        preview = JSON3.read(read(joinpath(REPO, path), String), Dict{String,Any})
        render_evaluation_request(frozen, extraction["preview_source_text"], model) == preview || error("The $model request preview changed")
    end
    frozen
end
end
