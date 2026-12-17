#!/usr/bin/env julia
using Dates, Downloads, JSON3, SHA, TOML
include(joinpath(@__DIR__, "..", "src", "SourceRetrieval.jl"))
using .SourceRetrieval: destination

function catalog_news()
    repo = dirname(@__DIR__)
    settings = TOML.parsefile(joinpath(repo, "config/sources.toml"))
    registry_path = joinpath(repo, "data/sources.toml")
    registry = TOML.parsefile(registry_path)
    filter!(entry -> entry["role"] != "source_text", registry["collections"])
    snapshot = string(Date(now(UTC)))
    cache = destination(repo, "data/local/source-indices")
    mkpath(cache)
    for id in sort(collect(keys(settings["news"])))
        spec = settings["news"][id]
        dataset, revision = spec["dataset"], spec["revision"]
        url = "https://huggingface.co/api/datasets/$dataset/revision/$revision?blobs=true"
        index_path = joinpath(cache, "$id-$revision.json")
        isfile(index_path) || Downloads.download(url, index_path)
        index = JSON3.read(read(index_path, String))
        String(index.sha) == revision || error("Unexpected source revision")
        pattern = Regex(spec["file_pattern"])
        files = Dict{String,Any}[]
        for item in index.siblings
            name = String(item.rfilename)
            occursin(pattern, name) || continue
            year = parse(Int, match(r"\d{4}", name).match)
            item.size == item.lfs.size || error("Inconsistent source size: $name")
            push!(files, Dict("path" => "news/$id/$snapshot/raw/$name",
                "url" => "https://huggingface.co/datasets/$dataset/resolve/$revision/$name",
                "bytes" => Int(item.size), "sha256" => String(item.lfs.sha256), "year" => year))
        end
        isempty(files) && error("No annual source files found: $id")
        sort!(files; by=f -> f["path"])
        years = sort(unique(file["year"] for file in files))
        manifest = Dict("source" => spec["name"], "source_url" => "https://huggingface.co/datasets/$dataset",
            "source_revision" => revision, "snapshot_date" => snapshot,
            "inventory_url" => url, "inventory_sha256" => bytes2hex(open(sha256, index_path)),
            "inventory_checked_at_utc" => string(now(UTC)) * "Z",
            "scope" => "Every annual source file listed at the pinned revision, without a year filter",
            "year_labels" => years, "data_directory" => "data/raw", "files" => files,
            "rights" => "CC-BY-4.0 dataset licence; provider describes the source texts as public domain")
        relative = "data/manifests/$id-$snapshot.toml"
        path = destination(repo, relative)
        open(io -> TOML.print(io, manifest; sorted=true), path, "w")
        push!(registry["collections"], Dict("id" => id, "name" => spec["name"],
            "enabled" => get(spec,"enabled",false),
            "role" => "source_text", "manifest" => relative,
            "manifest_sha256" => bytes2hex(open(sha256, path)), "files" => length(files),
            "bytes" => sum(file["bytes"] for file in files), "snapshot" => snapshot,
            "directory" => "news/$id/$snapshot", "source_url" => manifest["source_url"],
            "permission_url" => manifest["source_url"] * "#licensing-information",
            "analysis_permission" => manifest["rights"], "rights" => manifest["rights"],
            "period" => "$(first(years))–$(last(years)); all $(length(years)) available annual files",
            "scope" => manifest["scope"]))
        println(id, ": ", length(files), " files; ", first(years), "–", last(years), "; ", sum(f["bytes"] for f in files), " bytes")
    end
    registry["version"] = "source-registry-v5"
    open(io -> TOML.print(io, registry; sorted=true), registry_path, "w")
end

abspath(PROGRAM_FILE) == (@__FILE__) && catalog_news()
