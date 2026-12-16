#!/usr/bin/env julia
using Dates, Downloads, JSON3, SHA, TOML

length(ARGS) == 2 || error("Usage: julia --project=. scripts/fetch_local_model.jl DATA_ROOT CONFIG")
const REPO = normpath(joinpath(@__DIR__, ".."))
const ROOT = realpath(ARGS[1])
const CONFIG_PATH = abspath(ARGS[2])
const PLAN = TOML.parsefile(CONFIG_PATH)
const DIRECTORY = joinpath(ROOT, PLAN["output_directory"], Dates.format(now(UTC), "yyyymmddTHHMMSS"))
mkpath(DIRECTORY)
const MANIFEST_PATH = joinpath(REPO, PLAN["manifest_path"])
const DOWNLOADER = Downloads.Downloader()
DOWNLOADER.easy_hook = (easy, info)->Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_LOW_SPEED_TIME, 0)
digest(path) = bytes2hex(open(sha256, path))

function save_manifest(report)
    temporary = MANIFEST_PATH * ".tmp"
    open(io->TOML.print(io, report; sorted=true), temporary, "w")
    mv(temporary, MANIFEST_PATH; force=true)
end

function request(path, name; payload=nothing, stream=false)
    if !isnothing(payload)
        open(io->JSON3.write(io,payload), joinpath(DIRECTORY,name * "-request.json"), "w")
    end
    output_path = joinpath(DIRECTORY, name * (stream ? ".jsonl" : "-response.json"))
    response = open(output_path, "w") do output
        Downloads.request(PLAN["base_url"] * path;
            method=isnothing(payload) ? "GET" : "POST",
            headers=["Content-Type"=>"application/json"],
            input=isnothing(payload) ? nothing : IOBuffer(JSON3.write(payload)), output,
            downloader=DOWNLOADER, timeout=PLAN["timeout_seconds"], throw=false)
    end
    response isa Downloads.RequestError && throw(response)
    response.status == 200 || error("HTTP $(response.status): $(read(output_path,String))")
    if stream
        last_status = nothing
        for line in eachline(output_path)
            isempty(strip(line)) && continue
            last_status = JSON3.read(line)
            haskey(last_status,"error") && error(String(last_status["error"]))
        end
        !isnothing(last_status) && get(last_status,"status","") == "success" || error("Download did not finish successfully")
        return output_path
    end
    value = JSON3.read(read(output_path,String), Dict{String,Any})
    haskey(value,"error") && error(string(value["error"]))
    value
end

function main()
    cp(CONFIG_PATH, joinpath(DIRECTORY,"download-config.toml"))
    cp(@__FILE__, joinpath(DIRECTORY,"fetch_local_model.jl"))
    report = Dict{String,Any}("version"=>PLAN["version"], "status"=>"starting",
        "model"=>PLAN["model"], "source_url"=>PLAN["source_url"],
        "snapshot_date"=>string(Date(now(UTC))), "started_at_utc"=>string(now(UTC)),
        "scope"=>PLAN["scope"], "model_calls"=>0, "corpus_documents_read"=>0,
        "runtime_validation"=>"not_attempted", "extraction_validation"=>"not_attempted",
        "config_sha256"=>digest(CONFIG_PATH), "downloader_sha256"=>digest(@__FILE__),
        "progress_path"=>relpath(joinpath(DIRECTORY,"model-pull.jsonl"),ROOT))
    save_manifest(report)
    try
        registry_path = joinpath(DIRECTORY,"registry-manifest.json")
        Downloads.download(PLAN["registry_manifest_url"],registry_path; downloader=DOWNLOADER)
        registry = JSON3.read(read(registry_path,String))
        report["registry_manifest_url"] = PLAN["registry_manifest_url"]
        report["expected_model_digest"] = digest(registry_path)
        report["download_bytes"] = sum(layer["size"] for layer in registry["layers"])
        report["layers"] = [Dict("sha256"=>String(layer["digest"]), "bytes"=>layer["size"],
                                 "media_type"=>String(layer["mediaType"])) for layer in registry["layers"]]
        report["server_version"] = request("/api/version","server-version")["version"]
        request("/api/tags","installed-before")
        report["status"] = "downloading"
        save_manifest(report)
        println("Downloading $(PLAN["model"]): $(round(report["download_bytes"]/1e9;digits=2)) GB; progress $(report["progress_path"])")
        flush(stdout)
        request("/api/pull","model-pull"; payload=Dict("model"=>PLAN["model"],"stream"=>true),stream=true)
        tags = request("/api/tags","installed-after")
        model = only(filter(model->model["name"] == PLAN["model"], tags["models"]))
        replace(model["digest"],"sha256:"=>"") == report["expected_model_digest"] || error("Installed digest differs from the captured registry manifest")
        model["details"]["quantization_level"] == PLAN["expected_quantization"] || error("Unexpected quantization")
        request("/api/show","model-show"; payload=Dict("model"=>PLAN["model"]))
        report["installed_model"] = model
        report["status"] = "complete"
        report["finished_at_utc"] = string(now(UTC))
    catch error
        report["status"] = "failed"
        report["error"] = sprint(showerror,error)
        report["finished_at_utc"] = string(now(UTC))
    end
    report["artifacts"] = [Dict("path"=>relpath(joinpath(DIRECTORY,name),ROOT),
        "bytes"=>filesize(joinpath(DIRECTORY,name)), "sha256"=>digest(joinpath(DIRECTORY,name)))
        for name in sort(readdir(DIRECTORY)) if isfile(joinpath(DIRECTORY,name))]
    save_manifest(report)
    open(io->TOML.print(io,report;sorted=true),joinpath(DIRECTORY,"summary.toml"),"w")
    println("Download status: $(report["status"]); manifest: $MANIFEST_PATH")
    report["status"] == "complete" || exit(1)
end

main()
