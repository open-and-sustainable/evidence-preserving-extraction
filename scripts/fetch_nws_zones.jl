#!/usr/bin/env julia
using Dates, Downloads, SHA, TOML

# NWS public forecast zone to county correlation file (current definitions only;
# NWS does not publish historical versions). Used to relate county-level claim
# places to NOAA forecast-zone rows for link proposals. Never extraction input.
const URL = "https://www.weather.gov/source/gis/Shapefiles/County/bp16ap26.dbx"

function main(args)
    length(args) == 2 || error("Usage: julia scripts/fetch_nws_zones.jl DATA_ROOT SNAPSHOT_DATE")
    root = abspath(args[1]); repo = normpath(joinpath(@__DIR__, ".."))
    (root == repo || startswith(root, repo * "/")) && error("Data must live outside the repository")
    snapshot = string(Date(args[2]))
    path = joinpath(root, "gazetteer", "nws-zone-county", snapshot, basename(URL))
    mkpath(dirname(path))
    if !isfile(path)
        Downloads.download(URL, path * ".part"; timeout=180, headers=["User-Agent" => "weather-extremes-corpus research script"])
        mv(path * ".part", path)
    end
    first_line = open(readline, path)
    length(split(first_line, '|')) == 11 || error("Unexpected record layout: $first_line")
    manifest = Dict("source" => "NWS public forecast zone-county correlation file", "source_url" => URL,
        "definitions" => "current zones at download (file dated 16 Apr 2026); historical zone versions are not published",
        "snapshot_date" => snapshot, "verified_at_utc" => string(now(UTC)) * "Z", "data_root_env" => "WEATHER_EXTREMES_DATA",
        "role" => "County to forecast-zone relation for reference link proposals; never extraction input",
        "files" => [Dict("path" => relpath(path, root), "url" => URL, "bytes" => filesize(path), "sha256" => bytes2hex(open(sha256, path)))],
        "julia_version" => string(VERSION), "fetch_script_sha256" => bytes2hex(open(sha256, @__FILE__)))
    manifest_path = joinpath(repo, "data", "manifests", "nws-zone-county-$snapshot.toml")
    open(io -> TOML.print(io, manifest; sorted=true), manifest_path, "w")
    println("Manifest: $manifest_path")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
