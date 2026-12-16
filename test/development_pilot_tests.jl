include(joinpath(@__DIR__,"..","src","DevelopmentPilot.jl"))
using .DevelopmentPilot
@testset "Development pilot selection and comparison gates" begin
    rows=[Dict{String,Any}("document_id"=>string(i),"genre"=>"news","episode_ids"=>[string(i)],"length_eligible"=>i!=4,
        "buckets"=>Dict(f=>[i<=2 ? "positive_decile_01" : i==3 ? "positive_decile_10" : "zero"] for f in DevelopmentPilot.FIELDS)) for i in 1:5]
    a=select_documents(rows,["deaths_total","deaths_total"],3,"fixed")
    @test a==select_documents(reverse(rows),["deaths_total","deaths_total"],3,"fixed")
    @test Set(vcat([r["buckets"]["deaths_total"] for r in a[1:2]]...))==Set(["positive_decile_01","positive_decile_10"])
    @test length(unique(r["document_id"] for r in a))==3
    funnel=magnitude_funnel(rows,Set(["1","4"]))
    zero=only(filter(r->r["field"]=="deaths_total" && r["bucket"]=="zero",funnel))
    @test zero["length_excluded_documents"]==1 && zero["selected_documents"]==1
    claim=Dict{String,Any}("value"=>0,"upper_value"=>nothing,"qualification"=>"exact","evidence"=>"No one was hurt.")
    @test count_comparison(claim,0)=="unresolved_link" # Equality cannot confirm a candidate.
    @test count_comparison(claim,0;eligible=true)=="exact_agreement"
    claim["evidence"]=nothing
    @test count_comparison(claim,0;eligible=true)=="article_silent_or_potential_omission"
    claim["evidence"]="At least three people were hurt."; claim["value"]=3; claim["qualification"]="at_least"
    @test count_comparison(claim,5;eligible=true)=="bound_or_range_compatible"
    @test count_comparison(claim,2;eligible=true)=="bound_or_range_incompatible"
    claim["qualification"]="approximate"
    @test count_comparison(claim,3;eligible=true)=="approximate_requires_calibration"
    @test count_comparison(claim,nothing;eligible=true)=="reference_missing"
end
