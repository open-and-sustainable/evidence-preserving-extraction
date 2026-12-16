#!/usr/bin/env julia
using Dates, Downloads, JSON3, SHA, TOML

const CONFIG_PATH = normpath(joinpath(@__DIR__, "..", "config", "sources.toml"))
const CONFIG = TOML.parsefile(CONFIG_PATH)
const DATASET = CONFIG["news"]["dataset"]
const REVISION = CONFIG["news"]["revision"]
const PREFIX = "https://huggingface.co/datasets/$DATASET/resolve/$REVISION/"

function digest(path)
    open(sha256, path) |> bytes2hex
end

function main(args)
    length(args) == 2 || error("Usage: julia --project=. scripts/fetch_latimes.jl DATA_ROOT SNAPSHOT_DATE")
    root = abspath(args[1])
    repo = normpath(joinpath(@__DIR__, ".."))
    (root == repo || startswith(root, repo * "/")) && error("Data must live outside the repository")
    snapshot = string(Date(args[2]))
    manifest_path = joinpath(repo, "data", "manifests", "latimes-$snapshot.toml")
    ispath(manifest_path) && error("Acquisition manifest already exists; use retrieve_data.jl or choose a new snapshot date")
    directory = joinpath(root, "news", "latimes", snapshot)
    mkpath(joinpath(directory, "raw"))
    tree_url = "https://huggingface.co/api/datasets/$DATASET/tree/$REVISION/data?limit=100"
    tree_path = joinpath(directory, "files.json")
    isfile(tree_path) || Downloads.download(tree_url, tree_path)
    tree = JSON3.read(read(tree_path, String))
    # Boundary verified using dateTime statistics for all 13 source shards.
    # Files 0–7 contain every dated article in the study window, plus boundary years.
    selected_names = Set("train-" * lpad(i,5,'0') * "-of-00013.parquet" for i in CONFIG["news"]["shards"])
    selected = [f for f in tree if basename(String(f.path)) in selected_names]
    length(selected) == length(selected_names) || error("Missing configured source shards at the pinned revision")
    entries = Vector{Any}(undef, length(selected))
    semaphore = Base.Semaphore(3)
    @sync for (i, f) in enumerate(selected)
        @async Base.acquire(semaphore) do
            path = joinpath(directory, "raw", basename(String(f.path)))
            url = PREFIX * String(f.path)
            expected_sha = String(f.lfs.oid)
            expected_bytes = Int(f.size)
            if !isfile(path) || filesize(path) != expected_bytes || digest(path) != expected_sha
                part = path * ".part"
                run(`curl --fail --location --silent --show-error --retry 4 --retry-delay 2 --connect-timeout 20 --max-time 1800 --continue-at - --output $part $url`)
                filesize(part) == expected_bytes || error("Unexpected file size: $part")
                digest(part) == expected_sha || error("SHA-256 mismatch: $part")
                mv(part, path; force=true)
            end
            entries[i] = Dict("path" => relpath(path, root), "url" => url,
                              "sha256" => expected_sha, "bytes" => expected_bytes)
            println("Verified $(basename(path))")
        end
    end
    for (url, name) in ((PREFIX * "README.md", "README.md"), (tree_url, "files.json"))
        path = joinpath(directory, name)
        isfile(path) || Downloads.download(url, path)
        push!(entries, Dict("path" => relpath(path, root), "url" => url,
                            "sha256" => digest(path), "bytes" => filesize(path)))
    end
    config_path = CONFIG_PATH
    config = TOML.parsefile(config_path)
    manifest = Dict("source" => DATASET, "source_url" => "https://huggingface.co/datasets/$DATASET",
                    "source_revision" => REVISION, "snapshot_date" => snapshot,
                    "verified_at_utc" => string(now(UTC)) * "Z", "data_root_env" => "WEATHER_EXTREMES_DATA",
                    "study_region" => "California; article locations still require resolution from text",
                    "study_first_year" => config["study"]["first_year"], "study_last_year" => config["study"]["last_year"], "language" => "en",
                    "scope" => "Eight original shards covering all dated articles in the study window; includes boundary years; no topic or severity filter",
                    "licence" => CONFIG["news"]["reuse_licence"],
                    "files" => entries, "fetch_script_sha256" => digest(@__FILE__),
                    "julia_version" => string(VERSION), "config_version" => config["version"],
                    "config_sha256" => digest(config_path))
    open(io -> TOML.print(io, manifest; sorted=true), manifest_path, "w")
    println("Manifest: $manifest_path")
    println("Downloaded bytes: $(sum(e["bytes"] for e in entries))")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
