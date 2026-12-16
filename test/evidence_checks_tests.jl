isdefined(Main,:ExtractionContract) || include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","EvidenceChecks.jl"))
using .EvidenceChecks
@testset "Numeric quotes support compared values" begin
    config=load_evidence_checks(joinpath(@__DIR__,"..","config","evidence-checks-v1.toml"))
    count(v,e;q="exact",u=nothing)=Dict{String,Any}("value"=>v,"upper_value"=>u,"qualification"=>q,"evidence"=>e)
    status(c,f,text=c["evidence"])=evidence_status(c,f,text,config)
    # Counts stated without a numeral (development-full-v4 diagnosis).
    @test status(count(0,"No heat-related deaths had been reported in Los Angeles and Orange counties as of Tuesday."),"deaths")=="supported"
    @test status(count(0,"there were no reports of injuries or homes lost, authorities said"),"injuries")=="supported"
    @test status(count(1,"officials confirmed the heat-related death of a 64-year-old woman on June 26."),"deaths")=="supported"
    @test status(count(1,"The body of a melon picker was found July 14 next to a patch of ripe cantaloupes."),"deaths")=="supported"
    @test status(count(2,"a UCI soccer player and a boy on the San Fernando High School football team died of heatstroke"),"deaths")=="supported"
    @test status(count(1,"a UCI soccer player and a boy on the San Fernando High School football team died of heatstroke"),"deaths")=="supported"
    # Still unsupported: no person and no numeral, or a computed value.
    @test status(count(1,"the coroner's office said the cause of death was hyperthermia related to severe dehydration."),"deaths")=="value_not_in_quote"
    @test status(count(42,"About two-thirds of the 63 deaths occurred when the freeway collapsed.";q="approximate"),"deaths")=="value_not_in_quote"
    @test status(count(3,"a woman was hurt"),"injuries")=="value_not_in_quote"
    @test status(count(1,"a woman was hurt"),"deaths")=="value_not_in_quote"  # injury words do not support a death
    # Frozen literals still count; quotes must be exact.
    @test status(count(3,"the storm killed three people"),"deaths")=="supported"
    @test status(count(3,"the storm killed three people"),"deaths","The storm killed three people.")=="quote_not_in_text"
    @test status(count(nothing,"several were injured";q="unquantified"),"injuries")=="not_checked"
    money(a,e)=Dict{String,Any}("amount_as_written"=>a,"evidence"=>e)
    @test status(money("\$2 million","caused \$2 million in damage"),"damage_direct")=="supported"
    @test status(money("\$2 million","caused two million dollars in damage"),"damage_direct")=="value_not_in_quote"
    @test status(money(nothing,"roofs were torn off"),"damage_direct")=="not_checked"
end
