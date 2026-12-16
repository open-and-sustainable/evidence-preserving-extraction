#!/usr/bin/env julia
using Dates, Downloads, SHA, TOML

# GeoNames gazetteer (CC BY 4.0): one country's features with first- and
# second-order administrative codes, plus the admin2 code names. Used only to
# resolve place names, as the article writes them, to second-order
# administrative units (US counties) for link proposals and event assembly. It
# carries no damage or hazard information and lists places whether or not a
# damage database has records for them. The same files exist for every country.
const BASE = "https://download.geonames.org/export/dump/"

function fetch(url, path)
    isfile(path) && return path
    Downloads.download(url, path * ".part"; timeout=600)
    mv(path * ".part", path)
end
digest(path) = bytes2hex(open(sha256, path))

function main(args)
    length(args) == 3 || error("Usage: julia scripts/fetch_geonames.jl DATA_ROOT SNAPSHOT_DATE COUNTRY_CODE")
    root = abspath(args[1]); snapshot = string(Date(args[2])); country = uppercase(args[3])
    occursin(r"^[A-Z]{2}$", country) || error("Country code must be ISO 3166-1 alpha-2")
    repo = normpath(joinpath(@__DIR__, ".."))
    (root == repo || startswith(root, repo * "/")) && error("Data must live outside the repository")
    directory = joinpath(root, "gazetteer", "geonames", snapshot); mkpath(directory)
    archive = fetch(BASE * country * ".zip", joinpath(directory, country * ".zip"))
    admin2 = fetch(BASE * "admin2Codes.txt", joinpath(directory, "admin2Codes.txt"))
    extracted = joinpath(directory, country)
    if !isfile(joinpath(extracted, country * ".txt"))
        mkpath(extracted)
        run(`unzip -q -o $archive $(country * ".txt") -d $extracted`)
    end
    table = joinpath(extracted, country * ".txt")
    columns = length(split(readline(table), '\t'))
    columns == 19 || error("Unexpected GeoNames column count: $columns")
    rows = countlines(table)
    files = [Dict("path" => relpath(p, root), "url" => u, "bytes" => filesize(p), "sha256" => digest(p))
             for (p, u) in ((archive, BASE * country * ".zip"), (admin2, BASE * "admin2Codes.txt"), (table, "extracted from " * country * ".zip"))]
    manifest = Dict("source" => "GeoNames geographical database", "source_url" => BASE, "licence" => "CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/)",
        "country_code" => country, "snapshot_date" => snapshot, "verified_at_utc" => string(now(UTC)) * "Z", "data_root_env" => "WEATHER_EXTREMES_DATA",
        "role" => "Deterministic place-name to second-order administrative unit resolution for link proposals; never extraction input",
        "rows" => rows, "files" => files, "julia_version" => string(VERSION), "fetch_script_sha256" => digest(@__FILE__))
    manifest_path = joinpath(repo, "data", "manifests", "geonames-$(lowercase(country))-$snapshot.toml")
    open(io -> TOML.print(io, manifest; sorted=true), manifest_path, "w")
    println("Manifest: $manifest_path; rows $rows")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
