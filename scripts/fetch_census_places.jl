#!/usr/bin/env julia
using Dates, Downloads, SHA, TOML

# US Census Bureau 2020 place-by-county relationship file. Used only to resolve
# place names, as the article writes them, to counties for link proposals. It
# carries no damage or hazard information, and it lists places whether or not
# NOAA has records for them.
const URL = "https://www2.census.gov/geo/docs/reference/codes2020/national_place_by_county2020.txt"

function main(args)
    length(args) == 2 || error("Usage: julia scripts/fetch_census_places.jl DATA_ROOT SNAPSHOT_DATE")
    root = abspath(args[1])
    repo = normpath(joinpath(@__DIR__, ".."))
    (root == repo || startswith(root, repo * "/")) && error("Data must live outside the repository")
    snapshot = string(Date(args[2]))
    path = joinpath(root, "gazetteer", "census-place-county-2020", snapshot, basename(URL))
    mkpath(dirname(path))
    if !isfile(path)
        Downloads.download(URL, path * ".part"; timeout=180)
        mv(path * ".part", path)
    end
    header = open(readline, path)
    header == "STATE|STATEFP|COUNTYFP|COUNTYNAME|PLACEFP|PLACENS|PLACENAME|TYPE|CLASSFP|FUNCSTAT" || error("Unexpected header: $header")
    rows = countlines(path) - 1
    california = count(line -> startswith(line, "CA|"), eachline(path))
    manifest = Dict("source" => "US Census Bureau, 2020 Census national places by county", "source_url" => URL,
        "snapshot_date" => snapshot, "verified_at_utc" => string(now(UTC)) * "Z", "data_root_env" => "WEATHER_EXTREMES_DATA",
        "role" => "Deterministic place-name to county resolution for reference link proposals; never extraction input",
        "rows" => rows, "california_rows" => california,
        "files" => [Dict("path" => relpath(path, root), "url" => URL, "bytes" => filesize(path), "sha256" => bytes2hex(open(sha256, path)))],
        "julia_version" => string(VERSION), "fetch_script_sha256" => bytes2hex(open(sha256, @__FILE__)))
    manifest_path = joinpath(repo, "data", "manifests", "census-place-county-2020-$snapshot.toml")
    open(io -> TOML.print(io, manifest; sorted=true), manifest_path, "w")
    println("Manifest: $manifest_path; rows $rows; California rows $california")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
