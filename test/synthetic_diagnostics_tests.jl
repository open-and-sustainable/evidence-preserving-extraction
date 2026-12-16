include(joinpath(@__DIR__,"..","src","SyntheticDiagnostics.jl"))
using .SyntheticDiagnostics

@testset "Synthetic diagnostics preserve substantive differences" begin
    c=case("multiple_records")
    reversed=deepcopy(c["expected"])
    reverse!(reversed["records"])
    @test compare_fixture(c["expected"],reversed)["values_agree"]

    missing=deepcopy(c["expected"])
    pop!(missing["records"])
    comparison=compare_fixture(c["expected"],missing)
    @test !comparison["fields"]["injuries"]["values_agree"]
    @test comparison["fields"]["deaths"]["values_agree"]

    c=case("zero_and_missing")
    actual=deepcopy(c["expected"])
    actual["records"][1]["injuries"]=Dict(key=>nothing for key in keys(actual["records"][1]["injuries"]))
    @test !compare_fixture(c["expected"],actual)["fields"]["injuries"]["values_agree"]

    actual=deepcopy(c["expected"])
    actual["records"][1]["deaths"]["evidence"]="the storm killed three people"
    @test isempty(validate_output(contract,actual,c["text"]))
    comparison=compare_fixture(c["expected"],actual)
    @test comparison["values_agree"]
    @test !comparison["evidence_strings_agree"]

    c=case("unallocated_loss")
    actual=deepcopy(c["expected"])
    actual["records"][1]["damage_direct"]["amount_as_written"]="\$2 million"
    actual["records"][1]["damage_direct"]["currency_as_written"]="\$"
    actual["records"][1]["damage_direct"]["qualification"]="exact"
    @test !compare_fixture(c["expected"],actual)["fields"]["damage_direct"]["values_agree"]

    c=case("count_range")
    actual=deepcopy(c["expected"])
    actual["records"][1]["deaths"]["qualification"]="exact"
    actual["records"][1]["deaths"]["upper_value"]=nothing
    @test !compare_fixture(c["expected"],actual)["fields"]["deaths"]["values_agree"]
end
