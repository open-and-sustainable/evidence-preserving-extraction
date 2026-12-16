#!/usr/bin/env julia
# Verify source files without interpreting articles or contacting a model.
using Dates, SHA, TOML

const INVENTORY_REPO = normpath(joinpath(@__DIR__, ".."))
const INVENTORY_MANIFESTS = [
    "sources/noaa-storm-events-2026-11-01.toml",
    "sources/latimes-2026-11-01.toml",
]

function inventory_local_data(args)
    length(args) in (2, 3) || error("Usage: julia scripts/inventory_local_data.jl DATA_ROOT OUTPUT.toml [--verify-sha256]")
    verify_hashes = length(args) == 3
    verify_hashes && args[3] != "--verify-sha256" && error("Unknown option: $(args[3])")
    root, output = abspath(args[1]), abspath(args[2])
    isdir(root) || error("Data root does not exist: $root")
    ispath(output) && error("Output already exists; choose a new inventory path")
    collections = Dict{String,Any}[]
    for relative in INVENTORY_MANIFESTS
        manifest_path = joinpath(INVENTORY_REPO, relative)
        manifest = TOML.parsefile(manifest_path)
        missing, size_mismatches, hash_mismatches = String[], String[], String[]
        present = 0
        for file in manifest["files"]
            name = file["path"]
            isabspath(name) && error("Expected a relative source path: $name")
            path = abspath(joinpath(root, name))
            (path == root || startswith(path, root * "/")) || error("Source path escapes data root: $name")
            if !isfile(path)
                push!(missing, name)
                continue
            end
            present += 1
            filesize(path) == file["bytes"] || push!(size_mismatches, name)
            if verify_hashes && bytes2hex(open(sha256, path)) != file["sha256"]
                push!(hash_mismatches, name)
            end
        end
        push!(collections, Dict(
            "source" => manifest["source"], "snapshot_date" => manifest["snapshot_date"],
            "manifest" => relative, "manifest_sha256" => bytes2hex(open(sha256, manifest_path)),
            "declared_files" => length(manifest["files"]), "present_files" => present,
            "declared_bytes" => sum(file["bytes"] for file in manifest["files"]),
            "sha256_checked" => verify_hashes, "missing_files" => missing,
            "size_mismatches" => size_mismatches, "sha256_mismatches" => hash_mismatches,
            "passed" => isempty(missing) && isempty(size_mismatches) && isempty(hash_mismatches),
        ))
    end
    report = Dict("version" => "local-source-inventory-v1", "checked_at_utc" => string(now(UTC)) * "Z",
        "data_root_env" => "WEATHER_EXTREMES_DATA", "model_calls" => 0,
        "articles_parsed" => 0, "reserved_input_files_opened" => 0,
        "collections" => collections, "passed" => all(collection["passed"] for collection in collections))
    mkpath(dirname(output))
    open(io -> TOML.print(io, report; sorted=true), output, "w")
    report["passed"] || error("Local source inventory found missing or changed files; see $output")
    println("Verified $(sum(collection["present_files"] for collection in collections)) source files; inventory saved to $output")
    report
end

if abspath(PROGRAM_FILE) == @__FILE__
    inventory_local_data(ARGS)
end
