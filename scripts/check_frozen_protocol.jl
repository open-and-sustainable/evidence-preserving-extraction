#!/usr/bin/env julia
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract
manifest = isempty(ARGS) ? "sources/extraction-baseline-v1.toml" : only(ARGS)
contract = verify_frozen_contract(manifest)
println("Verified frozen baseline: $(contract.config["version"]), $(contract.config["prompt_version"]). No model was called.")
