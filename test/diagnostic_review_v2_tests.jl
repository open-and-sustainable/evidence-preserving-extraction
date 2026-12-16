include(joinpath(@__DIR__,"..","src","DiagnosticReviewV2.jl"))
include(joinpath(@__DIR__,"..","src","ReferenceMatchingV2.jl"))
using .DiagnosticReviewV2, .ReferenceMatchingV2
const REVIEW_SETTINGS=TOML.parsefile(joinpath(@__DIR__,"..","config","diagnostic-review-v2.toml"))
@testset "Additional literal support and semantic review stay distinct" begin
    @test extra_count_support("Both children drowned.","deaths",2,REVIEW_SETTINGS)=="both_people_with_death_predicate"
    @test isnothing(extra_count_support("Both children survived; one died later.","deaths",2,REVIEW_SETTINGS))
    @test isnothing(extra_count_support("Both children drowned.","deaths",3,REVIEW_SETTINGS))
    @test extra_count_support("No heat-related deaths had been reported.","deaths",0,REVIEW_SETTINGS)=="explicit_scoped_zero"
    @test isnothing(extra_count_support("No more than three deaths were reported.","deaths",0,REVIEW_SETTINGS))
    @test extra_count_support("The death of a 64-year-old woman was reported.","deaths",1,REVIEW_SETTINGS)=="singular_person_death"
    @test isnothing(extra_count_support("This meant the death of a company.","deaths",1,REVIEW_SETTINGS))
    @test nonmonetary_amount("77","destroyed 77 structures",REVIEW_SETTINGS)
    @test nonmonetary_amount("one","destroyed one home",REVIEW_SETTINGS)
    @test nonmonetary_amount("one","Someone reported one home destroyed.",REVIEW_SETTINGS)
    @test !nonmonetary_amount("77","repairs to 77 homes cost \$77",REVIEW_SETTINGS)
    @test nonmonetary_amount("more than 200","destroyed more than 200 homes; repairs cost \$2 million",REVIEW_SETTINGS)
    @test nonmonetary_amount("about 800 acres","burned about 800 acres",REVIEW_SETTINGS)
    @test !nonmonetary_amount("77","damage cost \$77 for repairs to homes",REVIEW_SETTINGS)
    @test !nonmonetary_amount("\$10 per acre","repairs cost \$10 per acre",REVIEW_SETTINGS)
    @test !nonmonetary_amount(nothing,"destroyed 77 homes",REVIEW_SETTINGS)
    record=deepcopy(case("zero_and_missing")["expected"]["records"][1])
    for field in ("place","date","deaths","injuries","damage_direct","loss_indirect"), key in keys(record[field])
        record[field][key]=nothing
    end
    record["deaths"]=Dict("value"=>2,"upper_value"=>nothing,"qualification"=>"exact","causal_scope"=>"unspecified","evidence"=>"Both children drowned.")
    output=Dict("records"=>[record])
    review=review_checks(contract,output,"Both children drowned.",REVIEW_SETTINGS)
    @test length(review["baseline_issues"])==1 && isempty(review["remaining_baseline_issues"])
    @test length(review["additional_literal_support"])==1 && !review["claim_filter_applied"]
    missing_quote=review_checks(contract,output,"Two children died in another town.",REVIEW_SETTINGS)
    @test isempty(missing_quote["additional_literal_support"])
    @test any(occursin("exact substring",issue) for issue in missing_quote["remaining_baseline_issues"])
    record["damage_direct"]=Dict("amount_as_written"=>"77","currency_as_written"=>nothing,"scope_as_written"=>"structures","qualification"=>"exact","evidence"=>"destroyed 77 structures")
    review=review_checks(contract,output,"Both children drowned. The storm destroyed 77 structures.",REVIEW_SETTINGS)
    @test any(flag["kind"]=="nonmonetary_measure_in_monetary_field" for flag in review["semantic_review_flags"])
    @test output["records"][1]["damage_direct"]["amount_as_written"]=="77" # No output repair or filtering.
end

@testset "Full-reference proposals never use damage numbers" begin
    @test resolve_date_v2("Monday afternoon","2006-09-06T07:00:00")["dates"]==["2006-09-04"]
    @test resolve_date_v2("late Saturday","2003-10-26T07:00:00")["dates"]==["2003-10-25"]
    @test resolve_date_v2("January 3, 1997")["dates"]==["1997-01-03"]
    @test resolve_date_v2("Monday","2006-09-04T07:00:00")["status"]=="ambiguous_weekday_at_publication_boundary"
    @test resolve_date_v2("over the last two weeks","2006-09-06T07:00:00")["status"]=="unresolved_date_expression"
    @test publication_lag_context("2006-09-06T07:00:00","2006-09-05")["buckets"]==["days_0_1","days_2_7"]
    @test !publication_lag_context("2006-09-06T07:00:00","2006-09-04")["timezone_conversion_performed"]
    @test publication_lag_context(nothing,"2006-09-04")["status"]=="unresolved"
    ref=Dict{String,Any}("episode_id"=>"e1","event_id"=>"r1","partition"=>"development","begin_date"=>"2006-09-04","end_date"=>"2006-09-04",
        "administrative_type"=>"C","administrative_name_as_reported"=>"ALPHA","raw"=>Dict("BEGIN_LOCATION"=>"HILL TOWN","END_LOCATION"=>nothing),"normalized"=>Dict("deaths_total"=>0))
    frame=reference_frame(ref)
    ref["normalized"]["deaths_total"]=999
    @test reference_frame(ref)==frame && !haskey(frame,"normalized") && !haskey(frame,"raw")
    record=Dict("place"=>Dict("as_written"=>"Alpha County"),"date"=>Dict("as_written"=>"Monday afternoon"))
    proposed=propose_episodes(record,[frame],"2006-09-06T07:00:00")
    @test length(proposed["proposals"])==1 && proposed["confirmed_links"]==0 && !proposed["damage_values_used"]
    frame["partition"]="evaluation"
    @test isempty(propose_episodes(record,[frame],"2006-09-06T07:00:00")["proposals"])
    frame["partition"]="development"; frame["administrative_type"]="Z"; frame["administrative_name"]="ALPHA COUNTY VALLEYS"
    zones=propose_episodes(record,[frame],"2006-09-06T07:00:00")
    @test zones["proposals"][1]["source_rows"][1]["place_relation"]=="county_name_overlaps_zone_requires_crosswalk"
    @test zones["confirmed_links"]==0
end
