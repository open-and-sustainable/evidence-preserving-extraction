#!/usr/bin/env julia
using Dates, SHA, TOML
include(joinpath(@__DIR__, "..", "src", "SourceRetrieval.jl"))
using .SourceRetrieval

function download_news(args)
    length(args) <= 1 || error("Usage: julia scripts/download_news.jl [CONCURRENT_DOWNLOADS]")
    concurrency = isempty(args) ? 4 : parse(Int, only(args))
    1 <= concurrency <= 8 || error("Use 1–8 concurrent downloads")
    repo = dirname(@__DIR__)
    root = destination(repo, "data/raw")
    report_path = destination(repo, "data/local/news-download.toml")
    registry = TOML.parsefile(joinpath(repo, "data/sources.toml"))
    ids = Set(e["id"] for e in registry["collections"] if e["role"] == "source_text")
    entries = [(collection["id"], file) for collection in source_collections(repo, "all")
        if collection["id"] in ids for file in collection["files"]]
    isempty(entries) && error("No news input is enabled; select a period aligned with the NOAA reference before downloading")
    # Start with the small annual partitions; every listed year remains in the queue.
    sort!(entries; by=entry -> entry[2]["bytes"])
    findings = [Dict{String,Any}("corpus" => id, "year" => file["year"],
        "path" => file["path"], "bytes" => file["bytes"], "status" => "pending") for (id,file) in entries]
    started = string(now(UTC)) * "Z"
    report_lock = ReentrantLock()
    function report()
        lock(report_lock) do
        value = Dict("started_at_utc" => started, "updated_at_utc" => string(now(UTC)) * "Z",
            "complete" => all(row["status"] == "verified" for row in findings),
            "files" => findings,
            "verified_files" => count(row -> row["status"] == "verified", findings),
            "verified_bytes" => sum((row["bytes"] for row in findings if row["status"] == "verified");init=0),
            "expected_files" => length(entries), "expected_bytes" => sum(row["bytes"] for row in findings))
        temporary = report_path * ".part"
        open(io -> TOML.print(io, value; sorted=true), temporary, "w")
        mv(temporary, report_path; force=true)
        end
    end
    function transfer(file)
        existing = inspect_file(root, file)
        existing["status"] == "verified" && return
        existing["status"] == "missing" || error("Existing input differs; preserved: $(file["path"])")
        path = destination(root, file["path"])
        partial = destination(root, file["path"] * ".part")
        mkpath(dirname(path))
        if !isfile(partial) || filesize(partial) != file["bytes"]
            run(`curl --disable --fail --location --silent --show-error --continue-at - --retry 6 --retry-delay 5 --retry-all-errors --connect-timeout 30 --speed-time 180 --speed-limit 1024 --output $partial $(file["url"])`)
        end
        filesize(partial) == file["bytes"] || error("Downloaded size differs: $(file["path"])")
        bytes2hex(open(sha256, partial)) == file["sha256"] || error("Downloaded checksum differs: $(file["path"])")
        destination(root, file["path"]) == path || error("Destination changed")
        mv(partial, path; force=false)
    end
    queue = Channel{Int}(length(entries))
    for index in eachindex(entries); put!(queue, index); end
    close(queue)
    report()
    @sync for _ in 1:concurrency
        @async for index in queue
            id, file = entries[index]
            findings[index]["status"] = "downloading"
            report()
            try
                transfer(file)
                findings[index]["status"] = "verified"
                println(now(UTC), " verified ", id, " ", file["year"], " (", file["bytes"], " bytes)")
            catch exception
                exception isa InterruptException && rethrow()
                findings[index]["status"] = "failed"
                findings[index]["error"] = sprint(showerror, exception)
                println(stderr, "FAILED ", file["path"], ": ", sprint(showerror, exception))
            end
            report()
            flush(stdout); flush(stderr)
        end
    end
    all(row["status"] == "verified" for row in findings) || error("Some files failed; rerun to resume. See data/local/news-download.toml")
end

abspath(PROGRAM_FILE) == (@__FILE__) && download_news(ARGS)
