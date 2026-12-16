#!/usr/bin/env julia
using Dates, DuckDB, JSON, SHA, TOML, Tables

const REPO = normpath(joinpath(@__DIR__, ".."))
const SOURCE = "sources/scoped-reference-comparison-v1-development.toml"

digest(path) = bytes2hex(open(sha256, path))

function review_queue(directory, manifest)
    file = only(row for row in manifest["artifacts"] if row["path"] == "scope-review-queue.csv")
    path = joinpath(directory, file["path"])
    digest(path) == file["sha256"] || error("Scope review queue checksum differs")
    db = DuckDB.DB()
    try
        result = DuckDB.execute(db, "SELECT * FROM read_csv(?, header=true, all_varchar=true)", [path])
        [Dict(string(k) => (ismissing(v) ? nothing : String(v)) for (k, v) in pairs(row)) for row in Tables.rows(result)]
    finally
        close(db)
    end
end

function group_queue(directory, manifest, queue)
    file = only(row for row in manifest["artifacts"] if row["path"] == "proposals.jsonl")
    path = joinpath(directory, file["path"])
    digest(path) == file["sha256"] || error("Proposal checksum differs")
    by_response = Dict{Tuple{String,Int},Vector{eltype(queue)}}()
    identities = Set{Tuple{String,Int,String}}()
    for row in queue
        key = (row["response_path"], parse(Int, row["record_index"]))
        identity = (key..., row["field"])
        identity in identities && error("Repeated field in scope review queue: $identity")
        push!(identities, identity)
        push!(get!(() -> eltype(queue)[], by_response, key), row)
    end

    groups = Dict{String,Any}()
    for line in eachline(path)
        proposal = JSON.parse(line)
        key = (proposal["response_path"], proposal["record_index"])
        haskey(by_response, key) || continue
        candidates = sort!(copy(proposal["ranking"]["top_episodes"]))
        top_rows = sort!([row["event_id"] for episode in proposal["proposals"]
            if episode["episode_id"] in candidates for row in episode["rows"]])
        record = proposal["record"]
        for row in pop!(by_response, key)
            field = row["field"]
            claim = record[field]
            gate = proposal["fields"][field]
            gate["jacquard"] == "evidence_supported" && gate["outcome"] == row["outcome"] || error("Queue field gate differs")
            all(k -> row[k] == proposal[k], ("cohort", "document_id", "model", "response_sha256")) || error("Queue identity differs")
            value = field == "damage_direct" ? claim["amount_as_written"] : string(claim["value"])
            row["claim"] == value && row["qualification"] == claim["qualification"] && row["evidence"] == claim["evidence"] || error("Queue claim differs")
            sort(split(row["top_episodes"], ';')) == candidates || error("Queue candidates differ")
            row["place_as_written"] == record["place"]["as_written"] && row["date_as_written"] == record["date"]["as_written"] || error("Queue place or date differs")
            claim_values = [(k, claim[k]) for k in sort!(collect(keys(claim))) if k != "evidence"]
            group_key = [row["cohort"], row["document_id"], field, claim_values,
                row["place_as_written"], row["date_as_written"], record["event"]["as_written"], record["hazard"]["type"],
                candidates, top_rows, row["outcome"]]
            id = bytes2hex(sha256(JSON.json(group_key)))
            group = get!(groups, id) do
                (; id, cohort=row["cohort"], document_id=row["document_id"], title=proposal["title"],
                    published_at_source=proposal["published_at_source"], field, claim=Dict(claim_values),
                    place_as_written=row["place_as_written"], date_as_written=row["date_as_written"],
                    event_as_written=record["event"]["as_written"], hazard_type=record["hazard"]["type"],
                    candidate_episode_ids=candidates, candidate_event_ids=top_rows, outcome=row["outcome"], members=[])
            end
            push!(group.members, (; model=row["model"], response_path=key[1], response_sha256=row["response_sha256"],
                record_index=key[2], evidence=row["evidence"]))
        end
    end
    isempty(by_response) || error("Queue records without saved proposals")
    sort!(collect(values(groups)); by=g -> (g.cohort, g.published_at_source, g.document_id, g.field, g.id))
end

function main()
    length(ARGS) == 2 || error("Usage: julia --project=environments/jacquard scripts/group_scope_review_queue.jl DATA_ROOT NEW_OUTPUT_DIRECTORY")
    root, output = realpath(ARGS[1]), abspath(ARGS[2])
    ispath(output) && error("Output directory already exists: $output")
    source = TOML.parsefile(joinpath(REPO, SOURCE))
    source_path = joinpath(root, source["manifest_path"])
    digest(source_path) == source["manifest_sha256"] || error("Scoped comparison manifest checksum differs")
    manifest = TOML.parsefile(source_path)
    manifest["partition"] == "development" || error("Expected a development report")
    queue = review_queue(dirname(source_path), manifest)
    groups = group_queue(dirname(source_path), manifest, queue)
    length(queue) == manifest["scope_review_queue"] == sum(g -> length(g.members), groups) || error("Review queue count differs")

    mkpath(dirname(output))
    mktempdir(dirname(output)) do temp
        path = joinpath(temp, "review-groups.jsonl")
        open(path, "w") do io
            for group in groups
                println(io, JSON.json(group))
            end
        end
        cohorts = Dict(cohort => Dict("groups" => count(g -> g.cohort == cohort, groups),
            "queue_entries" => count(r -> r["cohort"] == cohort, queue)) for cohort in unique(g.cohort for g in groups))
        report = Dict("version" => "development-scope-review-groups-v1", "created_at_utc" => string(now(UTC)),
            "partition" => "development", "source_manifest" => source["manifest_path"],
            "source_manifest_sha256" => source["manifest_sha256"], "script_sha256" => digest(@__FILE__),
            "julia_version" => string(VERSION), "project_manifest_sha256" => digest(joinpath(REPO, "environments/jacquard/Manifest.toml")),
            "queue_entries" => length(queue), "groups" => length(groups), "cohorts" => cohorts,
            "artifact_sha256" => digest(path), "artifact_bytes" => filesize(path),
            "policy" => "Review batching only. Group within a document when structured claim, place, date, event, hazard, top candidate IDs and outcome match. Retain every response and quote. Groups confer no scope decision or scoring equivalence.")
        open(io -> TOML.print(io, report; sorted=true), joinpath(temp, "manifest.toml"), "w")
        mv(temp, output)
    end
    println("Grouped ", length(queue), " saved review entries into ", length(groups), " review groups")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main()
