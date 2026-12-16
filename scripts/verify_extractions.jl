#!/usr/bin/env julia
using Dates, JSON, Jacquard, SHA, TOML, DuckDB, Tables
include(joinpath(@__DIR__, "..", "src", "JacquardVerification.jl"))
using .JacquardVerification

const REPO = normpath(joinpath(@__DIR__, ".."))
const CONFIG = "config/jacquard-verification-v1.toml"
const FIELDS = ("deaths", "injuries", "damage_direct")

function run_manifests(files)
    candidates = isempty(files) ? sort(readdir(joinpath(REPO, "sources"); join=true)) : files
    manifests = Dict{String,Any}()
    for path in candidates
        endswith(path, ".toml") || continue
        manifest = TOML.parsefile(path)
        if any(a -> endswith(a["path"], "provider-response.json"), get(manifest, "artifacts", []))
            manifests[abspath(path)] = manifest
        elseif !isempty(files)
            error("No saved extraction responses in $path")
        end
    end
    isempty(manifests) && error("No extraction runs found")
    manifests
end

function verify_run(root, manifest_path, manifest, verification, output_dir)
    artifacts = Dict(a["path"] => a for a in manifest["artifacts"])
    responses = sort!([p for p in keys(artifacts) if endswith(p, "provider-response.json")])
    results = Dict{String,Any}()
    report_path = joinpath(output_dir, manifest["version"] * ".jsonl")
    ispath(report_path) && error("Repeated run version: $(manifest["version"])")
    counts = Dict{String,Int}()
    rules = Dict{String,Any}()
    case_path = joinpath(get(manifest, "run_directory", ""), "fixed-cases.json")
    cohort_hash = get(manifest, "cohort_manifest_sha256", nothing)
    cohorts = verification.config["magnitude"]["cohorts"]
    cohort_index = findfirst(p -> digest(joinpath(REPO, p)) == cohort_hash, cohorts)
    metadata = Dict{String,Any}()
    if haskey(artifacts, case_path)
        for case in JSON.parse(read_pinned(root, artifacts[case_path]))
            metadata[case["case_id"]] = case
        end
    elseif !isnothing(cohort_index)
        cohort = cohorts[cohort_index]
        sidecars = only(filter(a -> endswith(a["path"], "/sidecars.jsonl"), TOML.parsefile(joinpath(REPO, cohort))["artifacts"]))
        for line in eachline(IOBuffer(read_pinned(root, sidecars)))
            meta = JSON.parse(line)
            metadata[meta["document_id"]] = meta
        end
    end
    field_counts = Dict{NTuple{6,String},Int}()
    open(report_path, "w") do io
        for path in responses
            request_path = replace(path, r"response\.json$" => "request.json")
            match_path = match(r"/(?:documents|cases)/([^/]+)/", path)
            isnothing(match_path) && error("No document or case identifier in $path")
            identifier = last(split(match_path[1], "__"; limit=2))
            result = verify_response(verification, identifier, read_pinned(root, artifacts[request_path]),
                read_pinned(root, artifacts[path]))
            result["request_path"] = request_path
            result["response_path"] = path
            result["request_sha256"] = artifacts[request_path]["sha256"]
            result["response_sha256"] = artifacts[path]["sha256"]
            meta = get(metadata, match_path[1], get(metadata, identifier, Dict{String,Any}()))
            genre = get(meta, "genre", startswith(identifier, "noaa-") ? "noaa_event_narrative" :
                match_path[1] == identifier && occursin(r"^[0-9a-f]{64}$", identifier) ? "news" : "synthetic_contract_example")
            group = get(meta, "group", manifest["version"])
            arm = replace(basename(path), r"-?provider-response\.json$" => "")
            result["genre"] = genre
            result["group"] = group
            result["arm"] = arm
            results[path] = result
            status = result["status"]
            counts[status] = get(counts, status, 0) + 1
            if haskey(result, "report")
                declared = result["report"]["rules"]
                id = declared["contract_id"]
                get!(rules, id, declared) == declared || error("Inconsistent Jacquard rules for $id")
                for claim in result["report"]["claims"]
                    field = split(claim["path"], '/')[4]
                    reason = get(claim, "reason", "")
                    key = (result["model"], group, genre, arm, field,
                        isempty(reason) ? claim["status"] : claim["status"] * "/" * reason)
                    field_counts[key] = get(field_counts, key, 0) + 1
                end
            end
            JSON.json(io, result)
            println(io)
        end
    end
    open(joinpath(output_dir, manifest["version"] * "-fields.csv"), "w") do io
        println(io, "model,group,genre,arm,field,status,claims")
        for (key, n) in sort!(collect(field_counts); by=first)
            println(io, join(csv_cell.((key..., n)), ','))
        end
    end
    summary = Dict("version" => manifest["version"], "responses" => length(responses), "status_counts" => counts, "rules" => rules,
        "source_manifest" => relpath(manifest_path, REPO), "source_manifest_sha256" => digest(manifest_path))
    println(manifest["version"], " ", length(responses), " responses ", JSON.json(counts))
    results, summary
end

function selected_results(manifest, results)
    by_document = Dict{String,Any}()
    chosen = Dict(r["document_id"] => r["answer_used"] for r in get(manifest, "document_results", []) if haskey(r, "answer_used"))
    for (path, result) in results
        id = result["document_id"]
        answer = get(chosen, id, nothing)
        if !isnothing(answer)
            part = answer == "first_pass" ? "first-pass" : answer
            endswith(path, "/$part/provider-response.json") || continue
        end
        haskey(by_document, id) && error("Multiple selected responses for $id in $(manifest["version"])")
        by_document[id] = result
    end
    by_document
end

csv_cell(value) = ismissing(value) || isnothing(value) ? "\"\"" : "\"" * replace(string(value), '"' => "\"\"") * "\""

function annotate_comparison(db, root, plan, run_cache, output_dir)
    run = TOML.parsefile(joinpath(REPO, plan["run_config"]))
    sources = Dict(model => abspath(joinpath(REPO, run["models"][model]["manifest_path"])) for model in plan["models"])
    all(haskey(run_cache, path) for path in values(sources)) || return nothing
    selected = Dict(model => selected_results(run_cache[path]...) for (model, path) in sources)
    comparison_manifest = TOML.parsefile(joinpath(REPO, plan["manifest_path"]))
    entry = only(filter(a -> endswith(a["path"], "/claims.csv"), comparison_manifest["artifacts"]))
    read_pinned(root, entry)
    table = DuckDB.execute(db, "SELECT * FROM read_csv(?, header=true, all_varchar=true, nullstr='')", [joinpath(root, entry["path"])])
    columns = Tuple(Tables.columnnames(Tables.columns(table)))
    size = 0
    counts = Dict{String,Int}()
    outcomes_by_scope = Dict{NTuple{5,String},Int}()
    fields = "damage_direct_scoped_outcome" in string.(columns) ? (FIELDS..., "damage_direct_scoped") : FIELDS
    open(joinpath(output_dir, plan["version"] * ".csv"), "w") do io
        added = [f * "_jacquard" for f in FIELDS]
        append!(added, [f * "_evidence_screened_outcome" for f in fields])
        println(io, join([string.(collect(columns)); added], ','))
        for raw in Tables.rows(table)
            row = Dict(string(k) => (ismissing(v) ? nothing : v) for (k, v) in pairs(raw))
            model, id, index = row["model"], row["document_id"], parse(Int, row["record_index"])
            result = selected[model][id]
            JacquardVerification.verify_record_identity(row, result, index)
            findings = [comparison_status(result, index, f, row[f * "_outcome"]) for f in FIELDS]
            outcomes = String[]
            for field in fields
                prior = row[field * "_outcome"]
                base_field = field == "damage_direct_scoped" ? "damage_direct" : field
                gate = findings[findfirst(==(base_field), FIELDS)]
                unchanged = prior in ("claim_absent", "not_linked", "multiple_reference_rows_not_summed") ||
                    gate in ("evidence_supported", "claim_absent", "unquantified_claim")
                outcome = unchanged ? prior : gate
                push!(outcomes, outcome)
                if field in FIELDS
                    key = "$model/$field/$gate"
                    counts[key] = get(counts, key, 0) + 1
                end
                scope = something(get(row, "comparison_scope", nothing), "unspecified_in_original_table")
                lag = something(get(row, "lag_bucket", nothing), "unresolved")
                key = (model, field, scope, lag, outcome)
                outcomes_by_scope[key] = get(outcomes_by_scope, key, 0) + 1
            end
            println(io, join(csv_cell.([collect(values(raw)); findings; outcomes]), ','))
            size += 1
        end
    end
    open(joinpath(output_dir, plan["version"] * "-field-outcomes.csv"), "w") do io
        println(io, "model,field,comparison_scope,lag_bucket,evidence_screened_outcome,records")
        for (key, n) in sort!(collect(outcomes_by_scope); by=first)
            println(io, join(csv_cell.((key..., n)), ','))
        end
    end
    println(plan["version"], " ", size, " comparison records")
    Dict("version" => plan["version"], "records" => size, "claims_csv" => entry["path"],
        "source_manifest" => plan["manifest_path"], "source_manifest_sha256" => digest(joinpath(REPO, plan["manifest_path"])),
        "claims_csv_sha256" => entry["sha256"], "gates" => counts)
end

function magnitude_audits(root, config, run_cache, output_dir)
    settings = config["magnitude"]
    plan = TOML.parsefile(joinpath(REPO, settings["reference_manifest"]))
    reference = only(filter(a -> endswith(a["path"], "/references.jsonl"), plan["derived_files"]))
    rows = [JSON.parse(line) for line in eachline(IOBuffer(read_pinned(root, reference)))]
    axes = settings["axes"]
    positive = Dict(axis => [r["normalized"][axis]["value"] for r in rows if
        r["normalized"][axis]["status"] == "reported" && r["normalized"][axis]["value"] > 0] for axis in axes)
    development = Dict(r["event_id"] => r["normalized"] for r in rows if r["partition"] == "development")
    stages = ["cohort", "response_saved", "jacquard_checked", "contract_valid"]
    audits = Dict{String,Any}[]
    for cohort_path in settings["cohorts"]
        cohort = TOML.parsefile(joinpath(REPO, cohort_path))
        artifact = only(filter(a -> endswith(a["path"], "/sidecars.jsonl"), cohort["artifacts"]))
        sidecars = [JSON.parse(line) for line in eachline(IOBuffer(read_pinned(root, artifact)))]
        cohort_hash = digest(joinpath(REPO, cohort_path))
        measurement(value) = value["status"] == "reported" ? Dict("state" => "parsed", "value" => value["value"]) :
            Dict("state" => value["status"])
        for path in sort!(collect(keys(run_cache)))
            manifest, results = run_cache[path]
            get(manifest, "cohort_manifest_sha256", nothing) == cohort_hash || continue
            selected = selected_results(manifest, results)
            items = map(sidecars) do sidecar
                id = sidecar["document_id"]
                result = get(selected, id, nothing)
                n = 1
                if !isnothing(result)
                    result["source_text_sha256"] == sidecar["input_sha256"] || error("Source text differs from cohort: $id")
                    n = result["status"] == "valid" ? 4 : haskey(result, "report") ? 3 : 2
                end
                refs = [development[event_id] for event_id in unique(sidecar["event_ids"])]
                Dict("item_id" => id, "passed_stages" => stages[1:n],
                    "values" => Dict(axis => [measurement(ref[axis]) for ref in refs] for axis in axes))
            end
            report = Jacquard.audit_sizes(Dict("stages" => stages, "reference_values" => positive, "items" => items))
            report["cutoffs"] == plan["decile_cutoffs"] || error("Jacquard cutoffs differ from the prepared reference cutoffs")
            file = manifest["version"] * ".json"
            open(io -> JSON.json(io, report), joinpath(output_dir, file), "w")
            by_stage = Dict(stage => count(i -> all(isempty, values(i["values"])) && stage in i["passed_stages"], items) for stage in stages)
            push!(audits, Dict("version" => manifest["version"], "cohort" => cohort["version"],
                "cohort_manifest_sha256" => cohort_hash, "reference_sha256" => reference["sha256"], "documents" => length(items),
                "documents_without_reference_candidate_by_stage" => by_stage,
                "report" => "magnitude/$file"))
        end
    end
    audits
end

function main()
    length(ARGS) >= 2 || error("Usage: julia --project=environments/jacquard scripts/verify_extractions.jl DATA_ROOT NEW_OUTPUT_DIRECTORY [RUN_MANIFEST ...] [--comparison CONFIG ...]")
    root, output_dir = realpath(ARGS[1]), abspath(ARGS[2])
    ispath(output_dir) && error("Output directory already exists: $output_dir")
    verification = load_verification(REPO, CONFIG)
    args = ARGS[3:end]
    separator = findfirst(==("--comparison"), args)
    if isnothing(separator)
        manifests = run_manifests(args)
        comparison_configs = filter(readdir(joinpath(REPO, "config", "diagnostics"); join=true)) do path
            occursin(r"^development-(full|money)-evaluation-v\d+\.toml$", basename(path))
        end
    else
        manifests = run_manifests(args[1:separator-1])
        comparison_configs = abspath.(args[separator+1:end])
        isempty(comparison_configs) && error("Supply comparison configuration paths after --comparison")
    end
    mkpath(dirname(output_dir))
    mktempdir(dirname(output_dir)) do temp
        checks = mkpath(joinpath(temp, "evidence"))
        comparisons = mkpath(joinpath(temp, "comparisons"))
        magnitude = mkpath(joinpath(temp, "magnitude"))
        run_cache = Dict{String,Any}()
        runs = Dict{String,Any}[]
        for path in sort!(collect(keys(manifests)))
            manifest = manifests[path]
            results, summary = verify_run(root, path, manifest, verification, checks)
            run_cache[path] = (manifest, results)
            push!(runs, summary)
        end
        evaluations = Dict{String,Any}[]
        db = DuckDB.DB()
        try
            for path in sort(comparison_configs)
                plan = TOML.parsefile(path)
                summary = annotate_comparison(db, root, plan, run_cache, comparisons)
                if isnothing(summary)
                    isnothing(separator) || error("Include all model run manifests for $path")
                else
                    summary["config_path"] = relpath(path, REPO)
                    summary["config_sha256"] = digest(path)
                    push!(evaluations, summary)
                end
            end
        finally
            close(db)
        end
        audits = magnitude_audits(root, verification.config, run_cache, magnitude)
        files = ["scripts/verify_extractions.jl", "src/JacquardVerification.jl", CONFIG,
            joinpath(verification.config["environment"], "Project.toml"), joinpath(verification.config["environment"], "Manifest.toml"),
            sort!(collect(values(verification.config["schemas"])))...]
        snapshots = mkpath(joinpath(temp, "configuration"))
        for relative in files
            destination = joinpath(snapshots, relative)
            mkpath(dirname(destination))
            cp(joinpath(REPO, relative), destination)
        end
        manifest = Dict("version" => verification.config["version"], "julia_version" => string(VERSION),
            "created_at_utc" => string(now(UTC)), "language" => verification.config["language"], "region" => verification.config["region"],
            "jacquard_version" => string(pkgversion(Jacquard)), "jacquard_revision" => verification.config["jacquard_revision"],
            "jacquard_library_sha256" => verification.library_digest, "model_calls" => 0,
            "runs" => runs, "comparisons" => evaluations, "magnitude_audits" => audits,
            "configuration" => Dict(path => digest(joinpath(REPO, path)) for path in files),
            "artifacts" => [Dict("path" => relpath(joinpath(dir, name), temp), "bytes" => filesize(joinpath(dir, name)),
                "sha256" => digest(joinpath(dir, name))) for (dir, _, names) in walkdir(temp) for name in sort(names)])
        open(io -> TOML.print(io, manifest; sorted=true), joinpath(temp, "manifest.toml"), "w")
        mv(temp, output_dir)
        println("Saved ", sum(r["responses"] for r in runs), " responses across ", length(runs), " runs and ", length(evaluations), " comparison tables to ", output_dir)
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && main()
