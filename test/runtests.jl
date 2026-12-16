using JSON3, Test, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract

contract = load_contract()
case(id) = JSON3.read(JSON3.write(only(filter(c -> c["id"]==id,contract.examples))),Dict{String,Any})
errors(example) = validate_output(contract,example["expected"],example["text"])

@testset "Versioned English-only contract" begin
    @test contract.config["language"] == "en"
    @test isempty(contract.config["evaluation"]["acceptance_targets"])
    @test length(unique(c["id"] for c in contract.examples)) == length(contract.examples)
    @test all(c["origin"]=="synthetic_contract_example" for c in contract.examples)
    @test render_prompt(contract) == render_prompt(load_contract())
    @test contract_fingerprint(contract)["rendered_prompt_sha256"] == contract_fingerprint(load_contract())["rendered_prompt_sha256"]
end

@testset "Each document starts a new request" begin
    text = "  A Unicode claim: £2 million.\n\n"
    first_request = render_messages(contract, "Previous article")
    request = render_messages(contract, text)
    @test [message["role"] for message in request] == ["system", "user"]
    @test request[1]["content"] == render_prompt(contract)
    @test request[2]["content"] == contract.config["input"]["document_prefix"] * text * contract.config["input"]["document_suffix"]
    @test !occursin("Previous article", request[2]["content"])
    @test first_request[2]["content"] != request[2]["content"]
end

@testset "Declared request and schema versions" begin
    request = render_request(contract,"  Entire source text.\n")
    @test request["messages"] == render_messages(contract,"  Entire source text.\n")
    @test !haskey(request,"expected") && !haskey(request,"reference")
    @test request["response_format"]["json_schema"]["schema"]["\$id"] == "urn:weather-extremes-corpus:extraction-v1"
    mktemp() do path, io
        config = deepcopy(contract.config)
        config["schema_version"] = "wrong-schema-version"
        TOML.print(io,config)
        close(io)
        @test_throws ErrorException load_contract(path)
    end
end

include("preparation_tests.jl")
include("synthetic_diagnostics_tests.jl")
include("development_pilot_tests.jl")
include("reference_frames_tests.jl")
include("diagnostic_review_v2_tests.jl")
include("reference_matching_v3_tests.jl")
include("date_reader_tests.jl")
include("link_ranking_tests.jl")
include("extraction_v2_tests.jl")
include("reference_comparison_tests.jl")
include("money_scope_tests.jl")
include("evidence_checks_tests.jl")
include("output_policy_tests.jl")
include("output_policy_v2_tests.jl")
include("qwen_token_counter_tests.jl")
include("gemma_token_counter_tests.jl")
include("prompt_experiment_tests.jl")
include("prompt_review_tests.jl")
include("evaluation_protocol_tests.jl")
include("source_retrieval_tests.jl")

@testset "Controlled contract examples, without model inference" begin
    for example in contract.examples
        @testset "$(example["id"])" begin
            @test isempty(errors(example))
        end
    end
end

@testset "Reject unsupported or inconsistent outputs" begin
    c=case("zero_and_missing")
    c["expected"]["records"][1]["deaths"]["value"]=42
    @test any(occursin("numeric value",e) for e in errors(c))

    c=case("zero_and_missing")
    c["expected"]["records"][1]["deaths"]["evidence"]="Three people died in an entirely different report."
    @test any(occursin("exact substring",e) for e in errors(c))

    c=case("zero_and_missing")
    c["expected"]["records"][1]["injuries"]["value"]=1
    @test !isempty(errors(c)) # An explicit zero does not support one injury.

    c=case("zero_and_missing")
    c["expected"]["records"][1]["deaths"]["evidence"]=nothing
    @test !isempty(errors(c))

    c=case("vague_injuries")
    c["expected"]["records"][1]["injuries"]["value"]=3
    @test !isempty(errors(c))

    c=case("count_range")
    c["expected"]["records"][1]["deaths"]["upper_value"]=2
    @test !isempty(errors(c))

    c=case("lower_bound_and_money")
    c["expected"]["records"][1]["deaths"]["upper_value"]=12
    @test !isempty(errors(c))

    c=case("lower_bound_and_money")
    c["expected"]["records"][1]["damage_direct"]["currency_as_written"]="USD"
    @test !isempty(errors(c))

    c=case("lower_bound_and_money")
    c["expected"]["records"][1]["damage_direct"]["amount_as_written"]="\$1,500,000"
    @test !isempty(errors(c))

    c=case("relative_date_and_early_toll")
    c["expected"]["records"][1]["date"]["as_written"]="2017-06-11"
    @test !isempty(errors(c))

    c=case("zero_and_missing")
    c["expected"]["records"][1]["place"]["as_written"]="06037"
    @test !isempty(errors(c))

    c=case("zero_and_missing")
    c["expected"]["records"][1]["place"]["as_written"]=" "
    @test !isempty(errors(c))

    c=case("lower_bound_and_money")
    c["expected"]["records"][1]["damage_direct"]["amount_as_written"]=" "
    @test !isempty(errors(c))

    c=case("zero_and_missing")
    c["expected"]["records"][1]["county_fips"]="06037"
    @test any(startswith(e,"schema:") for e in errors(c))

    for value in (-1,3.5,"3",true)
        c=case("zero_and_missing")
        c["expected"]["records"][1]["deaths"]["value"]=value
        @test !isempty(errors(c))
    end

    c=case("zero_and_missing")
    c["expected"]["records"][1]["deaths"]["qualification"]="probably"
    @test !isempty(errors(c))

    c=case("undefined_casualties")
    c["expected"]["records"][1]["ambiguities"]=Any[]
    @test !isempty(errors(c))

    c=case("qualitative_damage")
    c["expected"]["records"][1]["damage_direct"]["qualification"]=nothing
    @test !isempty(errors(c))
end

@testset "Count literals and checker boundaries" begin
    @test big(1234) in ExtractionContract.literal_counts("The flood injured 1,234 people.","injuries")
    @test big(105) in ExtractionContract.literal_counts("One hundred and five people were hurt.","injuries")
    @test ExtractionContract.literal_counts("Between three and five people died.","deaths") == Set(big.([3,5]))
    # Admissibility checks cannot determine extraction completeness. This must
    # not be mistaken for a model success score or an automatic omission check.
    @test isempty(validate_output(contract,Dict("records"=>Any[]),case("zero_and_missing")["text"]))
end
