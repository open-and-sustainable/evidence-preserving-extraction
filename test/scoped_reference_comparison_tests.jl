using Test, Dates
include(joinpath(@__DIR__, "..", "scripts", "report_scoped_comparison.jl"))
using .ReferenceMatchingV3: propose_episodes_v3

function fixture_frame(episode, event, partition; location="COSTA MESA", type="C", event_type="Heavy Rain", ending="1998-05-05")
    Dict{String,Any}("episode_id" => episode, "event_id" => event, "partition" => partition,
        "begin_date" => "1998-05-05", "end_date" => ending, "administrative_name" => "ORANGE",
        "administrative_type" => type, "event_type" => event_type, "begin_location" => location, "end_location" => location)
end

@testset "Proposal partition and record extent" begin
    settings = load_date_table(joinpath(REPO, "config/date-rules/english-v1.toml"))
    resolver(raw, publication) = resolve_date_v5(raw, publication, settings)
    record = Dict("place" => Dict("as_written" => "Orange County"), "date" => Dict("as_written" => "May 5, 1998"))
    frames = [fixture_frame("dev", "1", "development"), fixture_frame("eval", "2", "evaluation"), fixture_frame("guard", "3", "guard_band")]
    gazetteer = Dict("costa mesa" => Set(["orange"]))
    options = (; date_resolver=resolver, post_end_days=30, county_mentions=true, capitalised_places=true,
        proper_noun_boundaries=true, regions=nothing)
    proposals(partition) = propose_episodes_v4(record, frames, gazetteer, "1998-05-08T08:00:00"; partition, options...)
    development = proposals("development")
    @test only(development["proposals"])["episode_id"] == "dev"
    @test only(proposals("evaluation")["proposals"])["episode_id"] == "eval"
    @test_throws ArgumentError proposals("guard_band")
    old = propose_episodes_v3(record, frames, gazetteer, "1998-05-08T08:00:00"; options...)
    @test only(development["proposals"])["source_rows"] == only(old["proposals"])["source_rows"]
    @test !development["damage_values_used"]
    ranking = Dict("status" => "unique_top_candidate_not_confirmed", "top_episodes" => ["dev"])
    @test review_reason(ranking, development, record) == "county_claim_local_reference"
    ranking["status"] = "tied_top_candidates_not_confirmed"
    @test review_reason(ranking, development, record) == "unresolved_tied_episodes"
end

@testset "Reviewed rows and field-specific comparisons" begin
    frames = [merge(fixture_frame("A", "1", "development"), Dict("claim_days_after_reference_end" => 0)),
        merge(fixture_frame("B", "2", "development"), Dict("claim_days_after_reference_end" => 0))]
    proposal = Dict("partition" => "development", "proposals" => [Dict("episode_id" => r["episode_id"], "source_rows" => [r]) for r in frames])
    rank = Dict("compatible_event_types" => ["Heavy Rain"], "candidates" =>
        [Dict("episode_id" => r["episode_id"], "interval" => "inside", "hazard" => "compatible") for r in frames])
    review = Dict{String,Any}("decision" => "comparable", "reviewer" => "Fixture reviewer", "scope_basis" => "Two named, disjoint events",
        "reference_event_ids" => ["1", "2"], "asset_scope" => "property")
    @test_throws ArgumentError reviewed_rows(review, proposal, rank; after_end_grace_days=2)
    review["complete_and_nonoverlapping"] = true
    @test reviewed_rows(review, proposal, rank; after_end_grace_days=2) == frames
    @test_throws ArgumentError reviewed_rows(merge(review, Dict("reference_event_ids" => ["1", "1"])), proposal, rank; after_end_grace_days=2)
    frames[2]["claim_days_after_reference_end"] = 8
    @test_throws ArgumentError reviewed_rows(review, proposal, rank; after_end_grace_days=2)
    frames[2]["claim_days_after_reference_end"] = 0
    frames[2]["event_type"] = "Heat"
    @test_throws ArgumentError reviewed_rows(review, proposal, rank; after_end_grace_days=2)

    reported(value) = Dict("status" => "reported", "value" => value)
    values = Dict("deaths_direct" => reported(0), "deaths_total" => reported(4),
        "damage_property_usd_cents" => reported(2220000000), "damage_crops_usd_cents" => Dict("status" => "missing", "value" => nothing))
    lower_bound = Dict("qualification" => "more_than")
    evidence = Dict("parsed_amount" => Dict("value" => 600000000))
    money = compare_reviewed("damage_direct", lower_bound, evidence, review, [values])
    @test money.outcome == "bound_compatible" && isnothing(money.ratio)
    @test compare_reviewed("damage_direct", lower_bound, evidence, merge(review, Dict("asset_scope" => "property_and_crops")), [values]).outcome == "reference_missing"
    zero = Dict("qualification" => "exact", "value" => 0, "upper_value" => nothing, "causal_scope" => "direct")
    @test compare_reviewed("deaths", zero, nothing, review, [values]).outcome == "equal"
    @test compare_reviewed("deaths", merge(zero, Dict("causal_scope" => "unspecified")), nothing, review, [values]).outcome == "below_reference"
end
