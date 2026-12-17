#!/usr/bin/env julia
# Only the explicit fetch action contacts source servers. No article parsing or model calls.
using Dates, TOML
include(joinpath(@__DIR__, "..", "src", "SourceRetrieval.jl"))
using .SourceRetrieval

function retrieve_data(args)
    length(args) == 4 || error("Usage: julia scripts/retrieve_data.jl plan|verify|fetch COLLECTION_ID|all DATA_ROOT NEW_REPORT.toml")
    action, selection, raw_root, raw_report = args
    action in ("plan", "verify", "fetch") || error("Unknown retrieval action: $action")
    repo = normpath(joinpath(@__DIR__, ".."))
    root, report_path = abspath(raw_root), abspath(raw_report)
    (root == repo || startswith(root, repo * "/")) && error("Source data must live outside the repository")
    if ispath(root)
        actual = realpath(root)
        (actual == realpath(repo) || startswith(actual, realpath(repo) * "/")) && error("Source data must live outside the repository")
    end
    (ispath(report_path) || islink(report_path)) && error("Report exists; choose a new path")
    collections = source_collections(repo, selection)
    for collection in collections, file in collection["files"]
        destination(root, file["path"]) == report_path && error("Report would overwrite a source artifact")
    end
    # Preflight every file before any network access; preserve all existing artifacts.
    findings = [Dict("id" => collection["id"], "manifest" => collection["manifest"],
        "manifest_sha256" => collection["manifest_sha256"],
        "files" => [inspect_file(root, file; verify_sha256=action != "plan") for file in collection["files"]])
        for collection in collections]
    problems = any(file["status"] ∉ ("missing", "verified", "size_matches_hash_unchecked")
        for collection in findings for file in collection["files"])
    errors = String[]
    if action == "fetch" && !problems
        for (collection, finding) in zip(collections, findings), (file, item) in zip(collection["files"], finding["files"])
            item["status"] == "missing" || continue
            try
                merge!(item, retrieve_file(root, file))
            catch exception
                exception isa InterruptException && rethrow()
                item["status"] = "retrieval_failed"
                push!(errors, "$(file["path"]): $(sprint(showerror, exception))")
            end
        end
    end
    passed = !problems && isempty(errors) && (action == "plan" ||
        all(file["status"] in ("verified", "downloaded_and_verified") for collection in findings for file in collection["files"]))
    report = Dict("version" => "source-retrieval-v1", "action" => action,
        "checked_at_utc" => string(now(UTC)) * "Z", "collections" => findings,
        "data_root_env" => "WEATHER_EXTREMES_DATA", "passed" => passed,
        "network_requested" => action == "fetch", "articles_parsed" => 0, "model_calls" => 0,
        "missing_bytes" => sum((file["expected_bytes"] for collection in findings for file in collection["files"]
            if file["status"] == "missing"); init=0), "errors" => errors)
    mkpath(dirname(report_path))
    open(io -> TOML.print(io, report; sorted=true), report_path, "w")
    passed || error("Source files are missing, changed or unavailable; see $report_path. Existing files were preserved.")
    nothing
end

abspath(PROGRAM_FILE) == (@__FILE__) && retrieve_data(ARGS)
