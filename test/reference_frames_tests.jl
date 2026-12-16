include(joinpath(@__DIR__,"..","src","ReferenceFrames.jl"))
using .ReferenceFrames
@testset "Conservative date and administrative screening" begin
    @test resolve_date("Monday","2006-09-06T07:00:00")["dates"]==["2006-09-04"]
    @test resolve_date("Monday","2006-09-04T07:00:00")["status"]=="ambiguous_weekday_at_publication_boundary"
    @test resolve_date(nothing)["status"]=="missing_date"
    @test resolve_date("1980")["status"]=="unresolved_date_expression"
    record=Dict("place"=>Dict("as_written"=>"Riverside County"),"date"=>Dict("as_written"=>"Monday"))
    reference=Dict("administrative_type"=>"C","administrative_name_as_reported"=>"RIVERSIDE","begin_date"=>"2006-09-06","end_date"=>"2006-09-06")
    check=candidate_frame(record,reference,"2006-09-06T07:00:00")
    @test check["date_screen"]=="outside_source_row_interval"
    @test !check["confirmed_link"] && !check["numeric_values_used_for_linking"]
    reference["administrative_type"]="Z"
    @test candidate_frame(record,reference)["administrative_screen"]=="county_claim_requires_zone_crosswalk_and_extent_check"
    record["date"]["as_written"]="1980"
    @test candidate_frame(record,reference)["date_screen"]=="outside_source_row_year"
end
