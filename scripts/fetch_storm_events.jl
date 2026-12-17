#!/usr/bin/env julia
using Dates, Downloads, SHA, TOML

# Keep the original nationwide exports: geography and severity are not download filters.
const CONFIG_PATH = normpath(joinpath(@__DIR__, "..", "config", "sources.toml"))
const CONFIG = TOML.parsefile(CONFIG_PATH)
const BASE = CONFIG["noaa"]["base_url"]

function fetch(url, destination)
    mkpath(dirname(destination))
    temporary = destination * ".part"
    for attempt in 1:4
        try
            Downloads.download(url, temporary; timeout=180)
            mv(temporary, destination; force=true)
            return
        catch
            attempt == 4 && rethrow()
            sleep(2 * attempt)
        end
    end
end

function main(args)
    length(args) >= 2 || error("Usage: julia scripts/fetch_storm_events.jl DATA_ROOT SNAPSHOT_DATE [FIRST_YEAR LAST_YEAR]")
    root = abspath(args[1])
    repo = dirname(@__DIR__)
    allowed_root = joinpath(repo, "data", "raw")
    (root == allowed_root || startswith(root, allowed_root * "/")) || error("Data must stay inside data/raw")
    snapshot = string(Date(args[2]))
    manifest_path = joinpath(repo, "data", "manifests", "noaa-storm-events-$snapshot.toml")
    ispath(manifest_path) && error("Acquisition manifest already exists; use retrieve_data.jl or choose a new snapshot date")
    first_year = length(args) >= 3 ? parse(Int, args[3]) : CONFIG["noaa"]["first_year"]
    last_year = length(args) >= 4 ? parse(Int, args[4]) : CONFIG["noaa"]["last_year"]
    directory = joinpath(root, "noaa-storm-events", snapshot)
    listing_path = joinpath(directory, "index.html")
    if !isfile(listing_path)
        fetch(BASE, listing_path)
    end
    listing = read(listing_path, String)
    selected = Dict{Tuple{String,Int},String}()
    for m in eachmatch(r"href=\"(StormEvents_(details|fatalities|locations)-ftp_v[^\"]+_d(\d{4})_c(\d{8})\.csv\.gz)\"", listing)
        filename, kind, source_year, revision = m.captures
        y = parse(Int, source_year)
        first_year <= y <= last_year || continue
        key = (kind, y)
        if !haskey(selected, key) || filename > selected[key]
            selected[key] = filename
        end
    end
    isempty(selected) && error("No NOAA annual exports found in index")
    for y in first_year:last_year, kind in CONFIG["noaa"]["tables"]
        haskey(selected, (kind, y)) || error("Missing annual export: $kind $y")
    end
    entries = Any[]
    for (i, ((kind, y), filename)) in enumerate(sort!(collect(selected); by=x -> (x.first[2], x.first[1])))
        path = joinpath(directory, "raw", filename)
        url = BASE * filename
        isfile(path) || fetch(url, path)
        run(pipeline(`gzip -t $path`; stdout=devnull))
        digest = open(sha256, path) |> bytes2hex
        push!(entries, Dict("path" => relpath(path, root), "url" => url,
                            "sha256" => digest, "bytes" => filesize(path),
                            "table" => kind, "year" => y,
                            "source_revision_date" => string(Date(match(r"_c(\d{8})", filename)[1], dateformat"yyyymmdd")),
                            "source_revision_raw" => match(r"_c(\d{8})", filename)[1]))
        i % 10 == 0 && println("Verified $i / $(length(selected)) annual files")
    end
    for name in ("README", "Storm-Data-Bulk-csv-Format.pdf", "Storm-Data-Export-Format.pdf")
        path = joinpath(directory, name)
        isfile(path) || fetch(BASE * name, path)
        push!(entries, Dict("path" => relpath(path, root), "url" => BASE * name,
                            "sha256" => open(sha256, path) |> bytes2hex, "bytes" => filesize(path)))
    end
    push!(entries, Dict("path" => relpath(listing_path, root), "url" => BASE,
                        "sha256" => open(sha256, listing_path) |> bytes2hex, "bytes" => filesize(listing_path)))
    manifest = Dict("source" => "NOAA NCEI Storm Events", "source_url" => BASE,
                    "snapshot_date" => snapshot, "verified_at_utc" => string(now(UTC)) * "Z",
                    "first_year" => first_year, "last_year" => last_year,
                    "scope" => "Nationwide original annual exports, all rows, no severity filter; latest year may be partial",
                    "data_root_env" => "WEATHER_EXTREMES_DATA", "files" => entries,
                    "julia_version" => string(VERSION),
                    "config_version" => CONFIG["version"], "config_sha256" => open(sha256, CONFIG_PATH) |> bytes2hex,
                    "fetch_script_sha256" => open(sha256, @__FILE__) |> bytes2hex)
    mkpath(dirname(manifest_path))
    open(io -> TOML.print(io, manifest; sorted=true), manifest_path, "w")
    println("Manifest: $manifest_path")
    println("Annual files: $(length(selected)); total bytes: $(sum(e["bytes"] for e in entries))")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
