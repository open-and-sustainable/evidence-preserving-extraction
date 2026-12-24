#!/usr/bin/env julia
include(joinpath(@__DIR__,"..","src","ResultAnalysis.jl"))

function main(args)
    noaa = !isempty(args) && last(args) == "--noaa"
    paths = noaa ? args[1:end-1] : args
    length(paths) in (2,3) || error("Usage: analyze_results.jl INPUT.jsonl RESULTS_NAME [PLAN.json] [--noaa]")
    planfile = length(paths) == 3 ? paths[3] : nothing
    ResultAnalysis.analyze_file(paths[1], paths[2]; planfile, noaa)
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
