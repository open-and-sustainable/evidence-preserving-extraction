#!/usr/bin/env julia
using JSON3
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract

function check_contract(args)
    length(args)<=1 || error("Usage: julia --project=. scripts/check_extraction_contract.jl [CONFIG_PATH]")
    contract = isempty(args) ? load_contract() : load_contract(only(args))
    for example in contract.examples
        errors = validate_output(contract,example["expected"],example["text"])
        isempty(errors) || error("Invalid controlled example $(example["id"]): $(join(errors, "; "))")
    end
    println("Checked ",length(contract.examples)," synthetic contract examples. No model was run.")
    println("Validation level: ",contract.config["validation"]["scope"])
    println("Limitation: ",contract.config["validation"]["limitation"])
    println(JSON3.write(contract_fingerprint(contract)))
end

abspath(PROGRAM_FILE)==(@__FILE__) && check_contract(ARGS)
