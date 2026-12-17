#!/usr/bin/env julia
using Dates, TOML

function news_status()
    repo=dirname(@__DIR__)
    registry=TOML.parsefile(joinpath(repo,"data/sources.toml"))
    status_path=joinpath(repo,"data/local/news-download.toml")
    progress=isfile(status_path) ? TOML.parsefile(status_path) : Dict("files"=>[])
    rows=[]
    for collection in registry["collections"]
        collection["role"]=="source_text" || continue
        manifest=TOML.parsefile(joinpath(repo,collection["manifest"]))
        verified=filter(f->f["corpus"]==collection["id"]&&f["status"]=="verified",progress["files"])
        years=manifest["year_labels"]
        push!(rows,(collection["id"],first(years),last(years),length(years),collection["files"],collection["bytes"],length(verified),sum((f["bytes"] for f in verified);init=0),get(collection,"enabled",true)))
    end
    path=joinpath(repo,"data/coverage/acquisition.csv")
    mkpath(dirname(path))
    open(path,"w") do io
        println(io,"corpus,first_archive_year,last_archive_year,available_years,expected_files,expected_bytes,verified_files,verified_bytes,download_enabled")
        for row in rows;println(io,join(row,','));end
    end
    for row in rows
        println(row[1],": ",row[7],"/",row[5]," files verified; ",round(row[8]/1e9;digits=2),"/",round(row[6]/1e9;digits=2)," GB")
    end
end

abspath(PROGRAM_FILE)==(@__FILE__)&&news_status()
