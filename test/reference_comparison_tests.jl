include(joinpath(@__DIR__,"..","src","ReferenceComparison.jl"))
using .ReferenceComparison
@testset "Claims are compared as asserted" begin
    claim(v,q;u=nothing)=Dict("value"=>v,"qualification"=>q,"upper_value"=>u)
    ref(v)=Dict("status"=>"reported","value"=>v)
    @test compare_count(claim(2,"exact"),ref(4))=="below_reference"  # lag, not an error label
    @test compare_count(claim(0,"exact"),ref(0))=="equal"
    @test compare_count(claim(3,"more_than"),ref(4))=="bound_compatible"
    @test compare_count(claim(3,"more_than"),ref(3))=="bound_incompatible"
    @test compare_count(claim(2,"range";u=5),ref(4))=="bound_compatible"
    @test compare_count(claim(nothing,"unquantified"),ref(4))=="unquantified_claim"
    @test compare_count(claim(nothing,nothing),ref(4))=="claim_absent"
    @test compare_count(claim(2,"exact"),Dict("status"=>"missing","value"=>nothing))=="reference_missing"
    @test parse_usd_cents("\$20 million",nothing)==2_000_000_000
    @test parse_usd_cents("1.5 billion","dollars")==150_000_000_000
    @test isnothing(parse_usd_cents("more than 200",nothing))  # a count, not money
    @test parse_usd_cents("\$634-million",nothing)==63_400_000_000  # hyphenated scale, newspaper style
    @test parse_usd_cents("\$5.5-million",nothing)==550_000_000
    @test isnothing(parse_usd_cents("\$1 million to \$2 million",nothing))  # ranges stay unparsed
    @test isnothing(parse_usd_cents("\$5-10 million",nothing))
    @test isnothing(parse_usd_cents("\$5-million to \$10-million",nothing))
    money(a)=Dict("amount_as_written"=>a,"currency_as_written"=>nothing,"qualification"=>"approximate")
    @test first(compare_money(money("\$20 million"),ref(2_100_000_000),Dict("status"=>"missing","value"=>nothing)))=="within_10_percent"
    @test lag_bucket(1)=="days_0_1" && lag_bucket(nothing)=="unresolved"
end
