using Test, JSON
include(joinpath(@__DIR__, "..", "src", "JacquardVerification.jl"))
using .JacquardVerification

const REPO = normpath(joinpath(@__DIR__, ".."))
const SETTINGS = load_verification(REPO, "config/jacquard-verification-v1.toml")

function check_saved_answer(text, output; schema_name="extraction_baseline_v1", finish="stop")
    wrapper = SETTINGS.config["source_text"]
    request = Dict("model" => "test", "messages" => [
        Dict("role" => "system", "content" => "Extraction protocol fixture"),
        Dict("role" => "user", "content" => wrapper["prefix"] * text * wrapper["suffix"])],
        "response_format" => Dict("json_schema" => Dict("name" => schema_name,
            "schema" => SETTINGS.contracts[schema_name]["schema"])))
    response = Dict("choices" => [Dict("finish_reason" => finish,
        "message" => Dict("content" => JSON.json(output)))])
    verify_response(SETTINGS, "fixture", JSON.json(request), JSON.json(response))
end

@testset "Jacquard checks saved source text and comparison eligibility" begin
    cases = JSON.parse(read(joinpath(REPO, "test", "fixtures", "contract-cases-v2.json"), String))
    example = only(filter(c -> c["id"] == "zero_and_missing", cases))
    output, text = deepcopy(example["expected"]), example["text"]
    correct = check_saved_answer(" α\n" * text * "\nλ ", output)
    @test correct["status"] == "valid"
    @test comparison_status(correct, 1, "injuries", "equal") == "evidence_supported"
    @test comparison_status(correct, 1, "damage_direct", "claim_absent") == "claim_absent"

    output["records"][1]["place"]["evidence"] = "Different place"
    changed = check_saved_answer(text, output)
    @test comparison_status(changed, 1, "injuries", "equal") == "link_evidence_failed"
    @test comparison_status(changed, 1, "damage_direct", "claim_absent") == "claim_absent"
    @test comparison_status(check_saved_answer(text, output; finish="length"), 1, "injuries", "equal") == "verification_unavailable"
    @test comparison_status(check_saved_answer(text, Dict("records" => [Dict()])), 1, "injuries", "equal") == "schema_failed"
    @test check_saved_answer("", Dict("records" => []))["status"] == "valid"
end

@testset "Jacquard applies the current schema and checks each target field" begin
    cases = JSON.parse(read(joinpath(REPO, "test", "fixtures", "contract-cases-v3.json"), String))
    example = only(filter(c -> c["id"] == "zero_and_missing", cases))
    output, text = deepcopy(example["expected"]), example["text"]
    result = check_saved_answer(text, output; schema_name="extraction_v2_frozen")
    @test result["status"] == "valid"
    paths = [c["path"] for c in result["report"]["claims"]]
    @test all(f -> "#/records/0/$f" in paths, ("event", "hazard", "loss_indirect"))
    output["records"][1]["deaths"]["value"] = 99
    unsupported = check_saved_answer(text, output; schema_name="extraction_v2_frozen")
    @test comparison_status(unsupported, 1, "deaths", "equal") == "evidence_failed"
    @test comparison_status(unsupported, 1, "injuries", "equal") == "evidence_supported"
end
