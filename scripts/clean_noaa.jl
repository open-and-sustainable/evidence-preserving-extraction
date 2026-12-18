#!/usr/bin/env julia
using CSV, TOML
include(joinpath(@__DIR__, "..", "src", "SourceRetrieval.jl"))
using .SourceRetrieval

function clean_noaa(repo; prune=false, previous=nothing)
    config = TOML.parsefile(joinpath(repo,"config/sources.toml"))
    period = config["target_period"]
    years = period["first_year"]:period["last_year"]
    tables = config["noaa"]["tables"]
    root = destination(repo, "data/raw")
    files = only(source_collections(repo, "noaa"))["files"]
    annual = Dict((f["year"], f["table"]) => f for f in files if haskey(f,"year"))
    Set(keys(annual)) == Set(Iterators.product(years,tables)) ||
        error("The pinned NOAA snapshot must cover each study year and table")
    for f in files
        inspect_file(root,f)["status"] == "verified" || error("Check NOAA file $(f["path"])")
    end
    directory = only(unique(dirname(destination(root,f["path"])) for f in values(annual)))
    extras = String[]
    prior = isnothing(previous) ? nothing :
        Dict(f["path"]=>f for f in TOML.parsefile(previous)["files"])
    for name in readdir(directory)
        m = match(r"^StormEvents_(details|fatalities|locations)-ftp_v[0-9.]+_d([0-9]{4})_c[0-9]{8}\.csv\.gz$", name)
        isnothing(m) && continue
        parse(Int, m[2]) in years && continue
        path = destination(directory, name)
        isfile(path) || error("Unexpected NOAA path $name")
        if !isnothing(prior)
            f = prior[relpath(path,root)]
            inspect_file(root,f)["status"] == "verified" || error("Modified NOAA file $name")
        end
        push!(extras, path)
    end

    # CSV records may include quoted line breaks in event narratives.
    rows = NamedTuple[]
    localdir = destination(repo,"data/local/tmp")
    mkpath(localdir)
    mktempdir(localdir) do tmp
        for y in years
            counts = map(tables) do name
                path = destination(root,annual[(y,name)]["path"])
                work = joinpath(tmp,"annual.csv")
                run(pipeline(`gzip -dc $path`, stdout=work))
                count(_ -> true, CSV.Rows(work; select=[:EVENT_ID], reusebuffer=true, strict=true))
            end
            push!(rows, (;year=y, NamedTuple{Tuple(Symbol.(tables))}(counts)...))
        end
    end
    coverage = destination(repo,"data/coverage/noaa_year.csv")
    mkpath(dirname(coverage))
    CSV.write(coverage, rows)
    report = Dict("prune"=>prune, "verified_files"=>length(files),
                  "out_of_period"=>relpath.(extras,root))
    open(io->TOML.print(io,report), destination(repo,"data/local/noaa-cleaning.toml"),"w")
    prune && foreach(rm, extras)
end

if abspath(PROGRAM_FILE) == (@__FILE__)
    ARGS in (String[], ["--prune"]) || error("Usage: julia --project=. scripts/clean_noaa.jl [--prune]")
    clean_noaa(dirname(@__DIR__); prune=!isempty(ARGS))
end
