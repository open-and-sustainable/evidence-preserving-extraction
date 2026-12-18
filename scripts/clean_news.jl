#!/usr/bin/env julia
include(joinpath(@__DIR__, "..", "src", "NewsCoverage.jl"))
using .NewsCoverage: CORPORA, CLEAN, REPO
using .NewsCoverage.NewsCleaning: RAW, LOCAL, scan_zip, scan_nela, deduplicate
using .NewsCoverage.NewsCleaning.SourceRetrieval
using TOML

function verified_inputs()
    paths = Dict{String,String}()
    for id in CORPORA
        files = only(source_collections(REPO,id))["files"]
        for file in files
            inspect_file(RAW,file)["status"] == "verified" || error("Check input $(file["path"])")
        end
        archive = only(filter(f->endswith(f["path"], id == "3dlnews2" ? ".zip" : ".tsv.gz"),files))
        paths[id] = destination(RAW,archive["path"])
    end
    paths
end

function build_news(inputs, work)
    output = joinpath(work,"filtered")
    stage = joinpath(work,"3dlnews2")
    counts, conflicts = scan_zip(inputs["3dlnews2"], stage)
    deduplicate(stage,joinpath(output,"3dlnews2"),"3dlnews2",counts;conflicts)

    mktempdir(work) do temp
        tsv = joinpath(temp,"articles.tsv")
        run(pipeline(`gzip -dc $(inputs["media_storms"])`,stdout=tsv))
        counts = scan_nela(tsv, joinpath(temp,"local.jsonl.gz"))
        deduplicate(temp,joinpath(output,"media_storms"),"media_storms",counts)
    end
    output
end

# Prune only known files from the disabled CommonsWire snapshot.
function prune_commonswire(repo=REPO)
    registry = TOML.parsefile(destination(repo,"data/sources.toml"))
    entry = only(filter(e->e["id"]=="commonswire",registry["collections"]))
    get(entry,"enabled",true) && error("CommonsWire is enabled")
    manifest = destination(repo,entry["manifest"])
    SourceRetrieval.digest(manifest) == entry["manifest_sha256"] || error("Changed manifest")
    root = destination(repo,"data/raw")
    files = TOML.parsefile(manifest)["files"]
    paths = String[]
    base = destination(root,"news/commonswire")
    snapshot = destination(base,"v0.3.0")
    for file in files
        path = destination(root,file["path"])
        startswith(path,snapshot*"/") || error("Unexpected source path")
        status = inspect_file(root,file)["status"]
        status == "missing" && continue
        status == "verified" || error("Preserving changed file $(file["path"])")
        push!(paths,path)
    end
    foreach(rm,paths)
    for path in paths
        dir = dirname(path)
        while startswith(dir,base*"/") && isdir(dir) && isempty(readdir(dir))
            rm(dir)
            dir = dirname(dir)
        end
    end
    isdir(base) && isempty(readdir(base)) && rm(base)
end

function install_news(staged)
    mkpath(dirname(CLEAN))
    mv(staged,CLEAN;force=false)
end

function clean_news(;prune=false)
    mkpath(LOCAL)
    inputs = verified_inputs()
    result = if isdir(CLEAN)
        NewsCoverage.scan()
    else
        mktempdir(LOCAL) do work
            stage = build_news(inputs,work)
            checked = NewsCoverage.scan(stage)
            install_news(stage)
            checked
        end
    end
    NewsCoverage.publish(result)
    prune && prune_commonswire()
end

if abspath(PROGRAM_FILE) == (@__FILE__)
    ARGS in (String[],["--prune"]) || error("Usage: julia --project=. scripts/clean_news.jl [--prune]")
    clean_news(;prune=!isempty(ARGS))
end
