#!/usr/bin/env julia
using Dates, DuckDB, JSON3, SHA, Tables, TOML

sqlquote(s) = "'" * replace(String(s), "'" => "''") * "'"
digest(path) = bytes2hex(open(sha256, path))
rowdict(row) = Dict(string(k) => (ismissing(v) ? nothing : v) for (k, v) in pairs(row))

# Retain the original URL separately. This key only ignores HTTP/HTTPS, the
# optional www hostname prefix, and punctuation attached to prose citations.
function citation_key(url)
    cleaned = replace(String(url), r"[.,;]+$" => "")
    m = match(r"^https?://(?:www\.)?([^/?#]+)(.*)$"i, cleaned)
    isnothing(m) && return nothing
    lowercase(m[1]) * m[2]
end

function write_jsonl(path, rows)
    open(path, "w") do io
        for row in rows
            JSON3.write(io, row)
            write(io, '\n')
        end
    end
end

function main(args)
    length(args) == 3 || error("Usage: julia --project=. scripts/audit_noaa_sources.jl DATA_ROOT SOURCE_SNAPSHOT AUDIT_DATE")
    root = realpath(args[1])
    snapshot, audit_date = string.(Date.(args[2:3]))
    repo = realpath(joinpath(@__DIR__, ".."))
    (root == repo || startswith(root, repo * "/")) && error("Data must live outside the repository")
    config_path = joinpath(repo, "config", "sources.toml")
    config = TOML.parsefile(config_path)
    first_year, last_year = config["study"]["first_year"], config["study"]["last_year"]
    noaa_manifest_path = joinpath(repo, "sources", "noaa-storm-events-$snapshot.toml")
    news_manifest_path = joinpath(repo, "sources", "latimes-$snapshot.toml")
    noaa_manifest, news_manifest = TOML.parsefile(noaa_manifest_path), TOML.parsefile(news_manifest_path)
    noaa_paths = [joinpath(root, f["path"]) for f in noaa_manifest["files"] if get(f,"table","") == "details" && first_year <= f["year"] <= last_year]
    news_paths = [joinpath(root, f["path"]) for f in news_manifest["files"] if endswith(f["path"], ".parquet")]
    pathsql(paths) = "[" * join(sqlquote.(paths), ",") * "]"
    output_dir = joinpath(root, "source-assessments", audit_date, "noaa-sources")
    mkpath(output_dir)
    con = DuckDB.connect(DuckDB.DB())
    q(sql) = DuckDB.execute(con, sql)
    q("SET memory_limit='2GB'")
    q("SET threads=2")
    q("""
        CREATE TEMP TABLE records AS
        SELECT YEAR, EVENT_ID, EPISODE_ID, WFO, CZ_TYPE, CZ_FIPS, CZ_NAME,
               BEGIN_YEARMONTH, BEGIN_DAY, SOURCE, EVENT_NARRATIVE, EPISODE_NARRATIVE, filename
        FROM read_csv($(pathsql(noaa_paths)), all_varchar=true, union_by_name=true,
                      strict_mode=false, ignore_errors=false, filename=true)
        WHERE STATE=$(sqlquote(config["study"]["state_name"]))
    """)
    rows = [rowdict(r) for r in Tables.rows(q("SELECT * FROM records ORDER BY YEAR, EVENT_ID"))]
    expected = TOML.parsefile(joinpath(repo,"sources","coverage-$snapshot.toml"))["noaa_integrity"]["records"]
    length(rows) == expected || error("NOAA row count differs from the acquisition audit")
    sources = [rowdict(r) for r in Tables.rows(q("""
        SELECT upper(trim(coalesce(SOURCE,''))) AS source_normalized, count(*) AS records
        FROM records GROUP BY source_normalized ORDER BY records DESC, source_normalized
    """))]
    summary = Dict{String,Any}("records" => length(rows))
    for (label, field) in (("with_event_narrative", "EVENT_NARRATIVE"), ("with_episode_narrative", "EPISODE_NARRATIVE"))
        summary[label] = count(r -> !isempty(something(r[field], "")), rows)
    end
    combined(r) = something(r["EVENT_NARRATIVE"], "") * "\n" * something(r["EPISODE_NARRATIVE"], "")
    summary["with_url_marker"] = count(r -> occursin(r"https?://|www\."i, combined(r)), rows)
    latimes_rows = filter(r -> occursin(r"los angeles times|l\.?a\.? times|latimes\.com"i, combined(r)), rows)
    summary["with_latimes_mention"] = length(latimes_rows)
    references = Dict{String,Any}[]
    for row in rows, field in ("EVENT_NARRATIVE", "EPISODE_NARRATIVE")
        for m in eachmatch(r"\bhttps?://[^\s|<>\"']+"i, something(row[field], ""))
            push!(references, Dict("event_id"=>row["EVENT_ID"], "episode_id"=>row["EPISODE_ID"],
                "narrative_field"=>field, "source_raw"=>row["SOURCE"], "url_raw"=>m.match,
                "url_key"=>citation_key(m.match)))
        end
    end
    latimes_keys = sort!(unique([r["url_key"] for r in references if !isnothing(r["url_key"]) && startswith(r["url_key"], "latimes.com/")]))
    summary["distinct_latimes_citation_urls"] = length(latimes_keys)
    matches = Dict{String,Any}[]
    if !isempty(latimes_keys)
        key_list = "(" * join(sqlquote.(latimes_keys), ",") * ")"
        result = q("""
            SELECT filename,file_row_number,title,url,dateTime,text FROM read_parquet(
                $(pathsql(news_paths)), filename=true, file_row_number=true)
            WHERE regexp_replace(regexp_replace(url, '^https?://(www[.])?', '', 'i'), '[.,;]+\$', '') IN $key_list
            ORDER BY url, filename, file_row_number
        """)
        for row in Tables.rows(result)
            article = rowdict(row)
            article["source_shard"] = relpath(pop!(article,"filename"), root)
            article["body_sha256"] = bytes2hex(sha256(article["text"]))
            push!(matches, article)
        end
    end
    linked = Dict{String,Any}[]
    for article in matches
        key = citation_key(article["url"])
        citing = filter(r -> r["url_key"] == key, references)
        push!(linked, Dict("article_url"=>article["url"], "title"=>article["title"],
            "published_at_source"=>string(article["dateTime"]), "publication_timezone"=>"unspecified",
            "source_shard"=>article["source_shard"], "file_row_number"=>article["file_row_number"],
            "file_row_number_origin"=>0, "body_sha256"=>article["body_sha256"],
            "body_characters"=>length(article["text"]), "link_basis"=>"explicit_reference_url_match",
            "event_ids"=>sort!(unique([r["event_id"] for r in citing])),
            "episode_ids"=>sort!(unique([r["episode_id"] for r in citing]))))
    end
    summary["matched_latimes_article_rows"] = length(matches)
    summary["noaa_rows_citing_matched_articles"] = length(unique([id for link in linked for id in link["event_ids"]]))
    files = Any[]
    for (name, content) in (("explicit-url-references.jsonl", references), ("latimes-attribution-rows.jsonl", latimes_rows), ("matched-latimes-articles.jsonl", matches))
        path = joinpath(output_dir, name)
        write_jsonl(path, content)
        push!(files, Dict("path"=>relpath(path,root), "sha256"=>digest(path), "bytes"=>filesize(path)))
    end
    report = Dict("audit_version"=>"v1", "audit_date"=>audit_date, "source_snapshot"=>snapshot,
        "region"=>config["study"]["region"], "first_year"=>first_year, "last_year"=>last_year,
        "julia_version"=>string(VERSION), "audit_script_sha256"=>digest(@__FILE__),
        "config_sha256"=>digest(config_path), "noaa_manifest_sha256"=>digest(noaa_manifest_path),
        "news_manifest_sha256"=>digest(news_manifest_path), "summary"=>summary,
        "reporting_sources"=>sources, "recovered_references"=>linked, "derived_files"=>files,
        "official_source_definition_url"=>"https://www.ncei.noaa.gov/pub/data/swdi/stormevents/csvfiles/Storm-Data-Bulk-csv-Format.pdf",
        "official_source_policy_url"=>"https://www.weather.gov/media/directives/010_pdfs/pd01016005curr.pdf",
        "limitations"=>[
            "This is a provenance audit, not an evaluation sample or a relevance filter. No hazard metadata enters model inputs or article candidate selection.",
            "SOURCE is one category chosen for the event; it is not a bibliography or field-level lineage. Non-media source categories can coexist with media citations.",
            "An explicit URL proves the narrative references an article, not that every recorded value originated in it or that both document versions are identical.",
            "URL markers include links to non-news material; named-outlet reconstruction beyond the LA Times was not attempted.",
            "The recovered pairs are selected by citation availability and cannot establish representative extraction performance.",
            "Same-source agreement tests recovery of documented claims; independent corroboration remains unestablished."
        ])
    manifest_path = joinpath(repo,"sources","noaa-source-provenance-$audit_date.toml")
    open(io -> TOML.print(io,report;sorted=true),manifest_path,"w")
    println(JSON3.write(summary))
    println("Manifest: ",manifest_path)
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
