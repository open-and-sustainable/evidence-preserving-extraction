isdefined(Main,:ReferenceMatchingV2) || include(joinpath(@__DIR__,"..","src","ReferenceMatchingV2.jl"))
include(joinpath(@__DIR__,"..","src","MoneyScope.jl"))
using .MoneyScope
@testset "Dollar claims are compared with the part of NOAA they cover" begin
    config=load_money_scope(joinpath(@__DIR__,"..","config","money-scope-v1.toml"))
    @test asset_scope(nothing,config)==("both",false)
    @test asset_scope("damage",config)==("both",false)
    @test asset_scope("crop losses",config)==("crops",false)
    @test asset_scope("lemons",config)==("crops",true)
    @test asset_scope("citrus crop",config)==("crops",true)
    @test asset_scope("vegetable and strawberry crops",config)==("crops",true)
    @test asset_scope("crops and nursery stock",config)==("crops",false)  # a commodity added to the crops
    @test asset_scope("citrus orchards and other property",config)==("both",false)
    @test asset_scope("crop damage, mostly to lettuce, carrots, broccoli and cauliflower",config)==("crops",false)  # examples of a total
    @test asset_scope("farm economy, largely to the citrus, avocado and strawberry crops",config)==("crops",false)
    @test asset_scope("property",config)==("property",false)
    @test asset_scope("private and public property",config)==("property",false)
    @test asset_scope("homes, roads and other property",config)==("property",false)
    @test asset_scope("public property",config)==("property",true)
    @test asset_scope("highway system",config)==("property",true)
    @test asset_scope("Ancient Church of the East",config)==("property",true)
    @test asset_scope("roads, levees, farms and military facilities",config)==("both",true)
    places(xs...)=[Dict{String,Any}("place_name"=>n,"counties"=>c,"region"=>r) for (n,c,r) in xs]
    @test claim_extent(places(("glendale",["los angeles"],false)))==("sub_county",Set(["los angeles"]))
    @test claim_extent(places(("los angeles county",["los angeles"],false),("region:california",["los angeles","orange"],true)))==("county",Set(["los angeles"]))
    @test claim_extent(places(("region:southern california",["los angeles","orange"],true)))==("region",Set(["los angeles","orange"]))
    @test first(claim_extent(Dict{String,Any}[]))=="unknown"
    county(n)=Dict{String,Any}("administrative_type"=>"C","administrative_name"=>n)
    zone(cs)=Dict{String,Any}("administrative_type"=>"Z","administrative_name"=>"Coast","zone_counties"=>Set(cs))
    @test extent_relation(Set(["los angeles"]),[county("LOS ANGELES")])=="same"
    @test extent_relation(Set(["los angeles"]),[county("LOS ANGELES"),zone(["orange"])])=="narrower"
    @test extent_relation(Set(["los angeles","orange"]),[county("LOS ANGELES")])=="wider"
    @test extent_relation(Set(["los angeles","orange"]),[county("LOS ANGELES"),county("RIVERSIDE")])=="overlapping"
    @test extent_relation(Set(["los angeles"]),[Dict{String,Any}("administrative_type"=>"Z","administrative_name"=>"Coast")])=="unknown"
    @test comparison_class(false,"same",false)=="whole"
    @test comparison_class(false,"narrower",false)=="part"
    @test comparison_class(false,"same",true)=="part"
    @test comparison_class(true,"wider",false)=="wider_part"
    @test comparison_class(false,"unknown",false)=="whole_extent_unknown"
    reported(p,c)=Dict("damage_property_usd_cents"=>Dict("status"=>"reported","value"=>p),"damage_crops_usd_cents"=>isnothing(c) ? Dict("status"=>"missing","value"=>nothing) : Dict("status"=>"reported","value"=>c))
    @test target_value(reported(100,50),"both")==150 && target_value(reported(100,50),"crops")==50 && isnothing(target_value(reported(100,nothing),"crops"))
    @test first(scoped_outcome("part",40,100))=="part:within_reference"
    @test first(scoped_outcome("part",400,100))=="part:exceeds_reference"
    @test first(scoped_outcome("whole",105,100))=="whole:within_10_percent"
    @test first(scoped_outcome("wider",30,100))=="wider:below_half_reference"
    @test first(scoped_outcome("whole",5,nothing))=="whole:reference_missing"
    # A total with its breakdown: $281M = $85.4M + $66.5M + ... ; two unrelated amounts are not a breakdown.
    @test breakdown_components([281.0,85.4,66.5,46.6,36.7,26.1,13.8,5.5])==collect(2:8)
    @test isempty(breakdown_components([10.0,3.0]))
    @test isempty(breakdown_components([10.0,8.0,7.0]))
end
