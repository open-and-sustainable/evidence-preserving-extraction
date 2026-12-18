#!/usr/bin/env julia
using Dates, TOML
include(joinpath(@__DIR__, "..", "src", "SourceRetrieval.jl"))
using .SourceRetrieval

function news_status()
    repo=dirname(@__DIR__)
    registry=TOML.parsefile(joinpath(repo,"data/sources.toml"))
    rows=[]
    for collection in registry["collections"]
        collection["role"]=="source_text" || continue
        get(collection,"enabled",true) || continue
        manifest_path=destination(repo,collection["manifest"])
        SourceRetrieval.digest(manifest_path)==collection["manifest_sha256"] || error("Source manifest changed: $(collection["id"])")
        manifest=TOML.parsefile(manifest_path)
        verified=filter(f->inspect_file(joinpath(repo,"data/raw"),f)["status"]=="verified",manifest["files"])
        years=manifest["year_labels"]
        basis = collection["id"] == "3dlnews2" ? "query" : "release_period"
        push!(rows,(collection["id"],basis,first(years),last(years),length(years),collection["files"],collection["bytes"],length(verified),sum((f["bytes"] for f in verified);init=0)))
    end
    path=joinpath(repo,"data/coverage/acquisition.csv")
    mkpath(dirname(path))
    open(path,"w") do io
        println(io,"corpus,year_basis,first_year_label,last_year_label,year_labels,expected_files,expected_bytes,verified_files,verified_bytes")
        for row in rows;println(io,join(row,','));end
    end
end

abspath(PROGRAM_FILE)==(@__FILE__)&&news_status()
