#!/usr/bin/env julia
include(joinpath(@__DIR__, "verify_extractions.jl"))
for file in ("ReferenceMatchingV2", "ReferenceMatchingV3", "ReferenceMatchingV4", "DateReader", "LinkRanking",
        "ReferenceComparison", "ScopedReferenceComparison", "NoaaText")
    include(joinpath(REPO, "src", "$file.jl"))
end
using .ReferenceMatchingV2: reference_frame, publication_lag_context
using .ReferenceMatchingV3: load_gazetteer, load_geonames, load_regions, load_zone_crosswalk, attach_zone_counties!, attach_narrative_places!
using .ReferenceMatchingV4: propose_episodes_v4
using .DateReader: load_date_table, resolve_date_v5
using .LinkRanking: rank_candidates
using .ScopedReferenceComparison
using .NoaaText: noaa_details

const SCOPE_CONFIG = "config/scoped-reference-comparison-v1.toml"

function pinned_entry(manifest, key, path)
    only(a for a in TOML.parsefile(joinpath(REPO, manifest))[key] if a["path"] == path)
end

function reference_index(root, link, partition)
    paths = Dict{String,String}()
    function pinned(manifest, key, path)
        entry = pinned_entry(manifest, key, path)
        absolute = joinpath(root, path)
        filesize(absolute) == entry["bytes"] && digest(absolute) == entry["sha256"] || error("Reference input changed: $path")
        paths[path] = entry["sha256"]
        absolute
    end
    gazetteer = load_gazetteer(pinned(link["gazetteer_manifest"], "files", link["gazetteer_path"]); state=link["gazetteer_state"])
    claim_places = load_geonames(pinned(link["geonames_manifest"], "files", link["geonames_path"]),
        pinned(link["geonames_manifest"], "files", link["geonames_admin2_path"]); country=link["geonames_country"],
        admin1=link["gazetteer_state"], classes=Tuple(link["geonames_feature_classes"]))
    regions = load_regions(joinpath(REPO, link["region_table"]), union(values(gazetteer)...))
    frames = Dict{String,Any}[]
    normalized = Dict{String,Any}()
    years = Set{Int}()
    for line in eachline(pinned(link["prepared_reference_manifest"], "derived_files", link["reference_path"]))
        row = JSON.parse(line)
        row["partition"] == partition || continue
        frame = reference_frame(row)
        frame["administrative_code"] = string(row["administrative_code_as_reported"])
        push!(frames, frame)
        push!(years, row["source_year"])
        normalized[row["event_id"]] = row["normalized"]
    end
    isempty(frames) && error("Empty NOAA reference partition: $partition")
    zones = load_zone_crosswalk(pinned(link["zone_crosswalk_manifest"], "files", link["zone_crosswalk_path"]); state=link["gazetteer_state"])
    attach_zone_counties!(frames, zones)
    details = noaa_details(root, joinpath(REPO, link["noaa_manifest"]), years, link["noaa_state"], Set(keys(normalized)))
    Set(keys(details)) == Set(keys(normalized)) || error("NOAA narrative and reference row coverage differs")
    narratives = Dict(id => (row.event, row.episode) for (id, row) in details)
    attach_narrative_places!(frames, narratives, gazetteer; bare_county_exclusions=link["bare_county_exclusions"])
    event_types = Dict(id => row.type for (id, row) in details)
    for file in TOML.parsefile(joinpath(REPO, link["noaa_manifest"]))["files"]
        get(file, "table", "") == "details" && file["year"] in years || continue
        paths[file["path"]] = file["sha256"]
    end
    for frame in frames
        frame["event_type"] = event_types[frame["event_id"]]
    end
    date_table = load_date_table(joinpath(REPO, link["date_table"]))
    date_resolver(raw, publication) = resolve_date_v5(raw, publication, date_table; unstated_window_days=link["unstated_window_days"])
    (; frames, normalized, paths, claim_places, narratives, event_types, date_resolver, regions)
end

function saved_verifications(root, plan)
    archive = TOML.parsefile(joinpath(REPO, plan["verification_archive"]))
    path = joinpath(root, archive["manifest_path"])
    digest(path) == archive["manifest_sha256"] || error("Verification archive changed")
    (; directory=dirname(path), manifest=TOML.parsefile(path), sha256=archive["manifest_sha256"])
end

function verified_documents(root, manifest_path, plan, archive, verification)
    path = joinpath(REPO, manifest_path)
    manifest = TOML.parsefile(path)
    run = only(r for r in archive.manifest["runs"] if r["source_manifest"] == manifest_path)
    digest(path) == run["source_manifest_sha256"] || error("Run manifest changed: $manifest_path")
    file = only(a for a in archive.manifest["artifacts"] if a["path"] == "evidence/$(manifest["version"]).jsonl")
    results = Dict{String,Any}()
    for line in eachline(IOBuffer(read_pinned(archive.directory, file)))
        result = JSON.parse(line)
        results[result["response_path"]] = result
    end
    selected = selected_results(manifest, results)
    cohort_path = only(p for p in verification.config["magnitude"]["cohorts"] if digest(joinpath(REPO, p)) == manifest["cohort_manifest_sha256"])
    cohort = TOML.parsefile(joinpath(REPO, cohort_path))
    sidecar_file = only(a for a in cohort["artifacts"] if endswith(a["path"], "/sidecars.jsonl"))
    sidecars = [JSON.parse(line) for line in eachline(IOBuffer(read_pinned(root, sidecar_file)))]
    artifacts = Dict(a["path"] => a for a in manifest["artifacts"])
    for sidecar in sidecars
        sidecar["news_metadata"]["partition"] == plan["partition"] || error("Cohort contains a document from another partition")
        result = get(selected, sidecar["document_id"], nothing)
        isnothing(result) && continue
        result["source_text_sha256"] == sidecar["input_sha256"] || error("Verified Source text differs from cohort")
        for kind in ("request", "response")
            artifacts[result[kind * "_path"]]["sha256"] == result[kind * "_sha256"] || error("Verification references different provider artifacts")
        end
    end
    (; manifest, selected, sidecars, artifacts)
end

function write_csv_table(path, columns, rows)
    open(path, "w") do io
        println(io, join(columns, ','))
        for row in rows
            println(io, join(csv_cell.(row), ','))
        end
    end
end

function record_fields(record, proposal, ranking, result, index, normalized, reviews, after_end_grace_days)
    results = Dict{String,Any}()
    reason = review_reason(ranking, proposal, record)
    for field in TARGET_FIELDS
        claim = record[field]
        if field == "loss_indirect"
            path = "#/records/$(index-1)/$field"
            jacquard = only(c for c in result["report"]["claims"] if c["path"] == path)
            results[field] = Dict("outcome" => all(isnothing, values(claim)) ? "claim_absent" : "qualitative_review",
                "jacquard" => jacquard["status"])
            continue
        end
        gate = comparison_status(result, index, field, "")
        field_result = Dict{String,Any}("jacquard" => gate, "outcome" => gate == "evidence_supported" ? reason : gate)
        key = (result["response_path"], result["response_sha256"], index, field)
        if haskey(reviews, key)
            review = pop!(reviews, key)
            field_result["review"] = review
            if gate == "evidence_supported" && review["decision"] == "comparable"
                rows = reviewed_rows(review, proposal, ranking; after_end_grace_days)
                finding = only(c for c in result["report"]["claims"] if c["path"] == "#/records/$(index-1)/$field")
                comparison = compare_reviewed(field, claim, finding, review, [normalized[r["event_id"]] for r in rows])
                merge!(field_result, Dict(string(k) => v for (k, v) in pairs(comparison)))
                field_result["reference_episode_ids"] = unique(r["episode_id"] for r in rows)
                field_result["scope"] = length(rows) == 1 ? "single_row" : "reviewed_sum"
            elseif gate == "evidence_supported"
                field_result["outcome"] = "reviewed_" * review["decision"]
            end
        end
        results[field] = field_result
    end
    results
end

function scope_main()
    length(ARGS) in (2, 3) || error("Usage: julia --project=environments/jacquard scripts/report_scoped_comparison.jl DATA_ROOT NEW_OUTPUT_DIRECTORY [SCOPE_REVIEWS.toml]")
    root, output = realpath(ARGS[1]), abspath(ARGS[2])
    ispath(output) && error("Output directory already exists: $output")
    plan = TOML.parsefile(joinpath(REPO, SCOPE_CONFIG))
    review_entries = length(ARGS) == 3 ? TOML.parsefile(ARGS[3])["reviews"] : []
    for r in review_entries
        r["decision"] in ("comparable", "incompatible_scope", "unresolved_link", "unsupported_claim") || error("Unknown scope decision")
        all(k -> !isempty(strip(r[k])), ("reviewer", "scope_basis")) || error("Scope decision requires a reviewer and basis")
    end
    reviews = Dict((r["response_path"], r["response_sha256"], r["record_index"], r["field"]) => r for r in review_entries)
    length(reviews) == length(review_entries) || error("Duplicate scope decision")
    link = TOML.parsefile(joinpath(REPO, plan["link_config"]))
    rank = TOML.parsefile(joinpath(REPO, plan["ranking_config"]))
    archive = saved_verifications(root, plan)
    verification = load_verification(REPO, plan["verification_configuration"])
    for (path, sha) in archive.manifest["configuration"]
        digest(joinpath(REPO, path)) == sha || error("Verification configuration differs from the archive: $path")
    end
    index = reference_index(root, link, plan["partition"])
    println("Loaded ", length(index.frames), " ", plan["partition"], " NOAA rows")
    mkpath(dirname(output))
    mktempdir(dirname(output)) do temp
        documents, queue = Tuple[], Tuple[]
        summary, gates = Dict{NTuple{6,String},Int}(), Dict{NTuple{7,String},Int}()
        document_magnitude = Dict{NTuple{4,String},Vector{Int}}()
        proposed_event_ids = Set{String}()
        all_buckets = ["no_reference_candidate", "missing", "unparsed", "zero", ["positive_decile_" * lpad(i, 2, '0') for i in 1:10]...]
        axes = verification.config["magnitude"]["axes"]
        numeric = 0
        open(joinpath(temp, "proposals.jsonl"), "w") do io
            for (cohort, manifests) in sort!(collect(plan["cohorts"]); by=first), path in manifests
                run = verified_documents(root, path, plan, archive, verification)
                model = run.manifest["model"]["name"]
                for axis in axes, bucket in all_buckets
                    document_magnitude[(cohort, model, axis, bucket)] = zeros(Int, 3)
                end
                for sidecar in run.sidecars
                    id = sidecar["document_id"]
                    result = get(run.selected, id, nothing)
                    report = isnothing(result) ? nothing : get(result, "report", nothing)
                    status = isnothing(result) ? "response_not_selected" : result["status"]
                    records = []
                    if !isnothing(report) && report["format"]["schema_valid"]
                        raw = read_pinned(root, run.artifacts[result["response_path"]])
                        records = JSON.parse(only(JSON.parse(raw)["choices"])["message"]["content"])["records"]
                        isempty(records) && (status = "empty_extraction")
                    end
                    push!(documents, (cohort, model, id, status, length(records)))
                    for (axis, buckets) in sidecar["buckets"], bucket in (isempty(buckets) ? ["no_reference_candidate"] : buckets)
                        cell = document_magnitude[(cohort, model, axis, bucket)]
                        cell[1] += 1
                        cell[2] += !isnothing(report) && report["format"]["schema_valid"]
                        cell[3] += !isempty(records)
                    end
                    for (n, record) in enumerate(records)
                        meta = sidecar["news_metadata"]
                        publication = meta["published_at_source"]
                        proposal = propose_episodes_v4(record, index.frames, index.claim_places, publication;
                            partition=plan["partition"], date_resolver=index.date_resolver, regions=index.regions,
                            post_end_days=link["post_end_days"], county_mentions=link["county_mentions"],
                            capitalised_places=link["capitalised_places"], proper_noun_boundaries=link["proper_noun_boundaries"])
                        ranking = rank_candidates(proposal, record, meta["title"], index.event_types, rank; narratives=index.narratives)
                        fields = record_fields(record, proposal, ranking, result, n, index.normalized, reviews, rank["after_end_grace_days"])
                        reasons = review_reason(ranking, proposal, record)
                        for (field, finding) in fields
                            outcome = finding["outcome"]
                            if field != "loss_indirect" && !isempty(ranking["top_episodes"]) && !haskey(finding, "review") &&
                                    finding["jacquard"] == "evidence_supported"
                                claim = record[field]
                                value = field == "damage_direct" ? claim["amount_as_written"] : claim["value"]
                                push!(queue, (cohort, model, id, meta["title"], n, field, value, claim["qualification"],
                                    claim["evidence"], record["place"]["as_written"], record["date"]["as_written"],
                                    join(ranking["top_episodes"], ';'), outcome, result["response_path"], result["response_sha256"]))
                            end
                            lag = if haskey(finding, "reference_episode_ids")
                                ids = finding["review"]["reference_event_ids"]
                                starts = [r["begin_date"] for p in proposal["proposals"] for r in p["source_rows"] if r["event_id"] in ids]
                                join(publication_lag_context(publication, minimum(starts))["buckets"], ";")
                            else
                                "unreviewed"
                            end
                            key = (cohort, model, field, get(finding, "scope", "no_reviewed_scope"), lag, outcome)
                            summary[key] = get(summary, key, 0) + 1
                            numeric += haskey(finding, "reference") && !isnothing(finding["reference"])
                            for (axis, buckets) in sidecar["buckets"], bucket in (isempty(buckets) ? ["no_reference_candidate"] : buckets)
                                key_by_size = (cohort, model, field, axis, bucket, finding["jacquard"], outcome)
                                gates[key_by_size] = get(gates, key_by_size, 0) + 1
                            end
                        end
                        candidates = [Dict("episode_id" => p["episode_id"], "rows" => [merge(r,
                            Dict("publication_lag" => publication_lag_context(publication, r["begin_date"]))) for r in p["source_rows"]])
                            for p in proposal["proposals"]]
                        union!(proposed_event_ids, (r["event_id"] for p in proposal["proposals"] for r in p["source_rows"]))
                        JSON.json(io, Dict("cohort" => cohort, "model" => model, "document_id" => id, "title" => meta["title"],
                            "published_at_source" => publication, "record_index" => n, "response_path" => result["response_path"],
                            "response_sha256" => result["response_sha256"],
                            "record" => record, "date_resolution" => proposal["date_resolution"], "ranking" => ranking,
                            "proposals" => candidates, "scope_status" => reasons, "fields" => fields))
                        println(io)
                    end
                end
                println(cohort, " ", model, ": ", length(run.sidecars), " documents")
            end
        end
        isempty(reviews) || error("Scope reviews did not match saved records")
        write_csv_table(joinpath(temp, "documents.csv"), ("cohort", "model", "document_id", "status", "records"), documents)
        write_csv_table(joinpath(temp, "scope-review-queue.csv"), ("cohort", "model", "document_id", "title", "record_index", "field", "claim",
            "qualification", "evidence", "place_as_written", "date_as_written", "top_episodes", "outcome", "response_path", "response_sha256"), queue)
        open(joinpath(temp, "candidate-narratives.jsonl"), "w") do io
            for id in sort!(collect(proposed_event_ids))
                event, episode = index.narratives[id]
                JSON.json(io, Dict("event_id" => id, "event_type" => index.event_types[id], "event_narrative" => event, "episode_narrative" => episode))
                println(io)
            end
        end
        write_csv_table(joinpath(temp, "field-outcomes.csv"), ("cohort", "model", "field", "scope", "lag_buckets", "outcome", "records"),
            [(key..., value) for (key, value) in sort!(collect(summary); by=first)])
        write_csv_table(joinpath(temp, "magnitude.csv"), ("cohort", "model", "field", "axis", "bucket", "jacquard", "outcome", "records"),
            [(key..., value) for (key, value) in sort!(collect(gates); by=first)])
        write_csv_table(joinpath(temp, "documents-by-magnitude.csv"), ("cohort", "model", "axis", "bucket", "documents", "schema_valid", "with_records"),
            [(key..., value...) for (key, value) in sort!(collect(document_magnitude); by=first)])
        configuration = [SCOPE_CONFIG, plan["link_config"], plan["ranking_config"], plan["verification_configuration"], plan["verification_archive"],
            link["date_table"], link["region_table"], link["noaa_manifest"], link["prepared_reference_manifest"],
            "scripts/report_scoped_comparison.jl", "scripts/verify_extractions.jl", "environments/jacquard/Manifest.toml",
            ["src/$file.jl" for file in ("JacquardVerification", "ReferenceMatchingV2", "ReferenceMatchingV3", "ReferenceMatchingV4", "DateReader", "LinkRanking",
                "ReferenceComparison", "ScopedReferenceComparison", "NoaaText")]...]
        manifest = Dict("version" => plan["version"], "language" => plan["language"], "region" => plan["region"], "partition" => plan["partition"],
            "model_calls" => 0, "reserved_input_files_opened" => 0, "created_at_utc" => string(now(UTC)),
            "julia_version" => string(VERSION), "verification_archive_sha256" => archive.sha256, "scope_reviews" => length(review_entries),
            "reviewed_numeric_comparisons" => numeric, "scope_review_queue" => length(queue),
            "model_documents" => length(documents), "model_records" => sum(last, documents),
            "reference_rows" => length(index.frames), "reference_inputs" => index.paths, "configuration" => Dict(p => digest(joinpath(REPO, p)) for p in configuration),
            "artifacts" => [Dict("path" => name, "bytes" => filesize(joinpath(temp, name)), "sha256" => digest(joinpath(temp, name))) for name in sort(readdir(temp))])
        length(ARGS) == 3 && (manifest["scope_reviews_sha256"] = digest(ARGS[3]))
        open(io -> TOML.print(io, manifest; sorted=true), joinpath(temp, "manifest.toml"), "w")
        mv(temp, output)
        println("Saved ", length(documents), " model documents and ", sum(last, documents), " records. Reviewed numeric comparisons: $numeric")
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && scope_main()
