#!/usr/bin/env julia
include(joinpath(@__DIR__,"..","src","NewsCoverage.jl"))

if abspath(PROGRAM_FILE) == (@__FILE__)
    isempty(ARGS) || error("Usage: julia --project=. scripts/summarize_downloaded_news.jl")
    NewsCoverage.publish(NewsCoverage.scan())
end
