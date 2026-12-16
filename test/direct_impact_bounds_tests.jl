using Test
include(joinpath(@__DIR__, "..", "scripts", "run_attribution_pilot.jl"))

@testset "Inclusive upper bounds in the direct-impact verifier" begin
    plan = TOML.parsefile(joinpath(REPO, PLAN))
    spec = TOML.parsefile(joinpath(REPO, PILOT))
    schema = JSON.parsefile(joinpath(REPO, plan["schema"]))
    original = direct_verifier(REPO, plan, schema)
    revised = pilot_verifier(plan, spec, schema)
    wrapper = original.baseline.config["source_text"]
    source = "The flood damaged as many as 35 homes. Repairs will cost as much as \$50,000."
    request = Dict("messages" => [Dict("role" => "system", "content" => "Extraction protocol fixture"),
        Dict("role" => "user", "content" => wrapper["prefix"] * source * wrapper["suffix"])],
        "response_format" => Dict("json_schema" => Dict("name" => original.schema_id, "schema" => schema)))
    occurrence = "The flood damaged as many as 35 homes."
    record = Dict("field" => "damage_direct", "impact_scope" => "direct",
        "affected_scope" => nothing, "impact_place" => nothing, "impact_date" => nothing,
        "reported_as_of" => nothing, "speaker" => nothing,
        "occurrence" => Dict("status" => "occurred", "evidence" => occurrence),
        "attribution" => Dict("status" => "asserted", "evidence" => [occurrence]),
        "event" => Dict("identification" => "specific", "hazard_type" => "flood", "name" => nothing,
            "description" => Dict("as_written" => "flood", "evidence" => occurrence),
            "place" => nothing, "date" => nothing, "characterization" => []),
        "measurements" => [Dict("kind" => "asset_count", "as_written" => "35", "unit_as_written" => "homes",
            "qualification" => "at_most", "evidence" => occurrence),
            Dict("kind" => "monetary_value", "as_written" => "\$50,000", "unit_as_written" => "\$",
                "qualification" => "at_most", "evidence" => "Repairs will cost as much as \$50,000.")])
    output = Dict("records" => [record])
    verify(verifier) = verify_direct_impact(verifier, "fixture", request, output)

    @test length(verify(original)["findings"]) == 2
    @test isempty(verify(revised)["findings"])
    @test verify(revised)["status"] == "checked"

    count = record["measurements"][1]
    count["qualification"] = "at_least"
    @test only(verify(revised)["findings"])["reason"] == "qualification_cue_review"
    count["qualification"] = "exact"
    count["as_written"] = "as many as 35"
    @test only(verify(revised)["findings"])["reason"] == "exact_with_qualification_cue_review"
    count["qualification"] = "at_most"
    count["as_written"] = "36"
    @test verify(revised)["status"] == "review"
end
