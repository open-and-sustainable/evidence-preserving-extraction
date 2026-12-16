#!/usr/bin/env julia
using CodecZlib, Dates, DuckDB, SHA, Tables, TOML

function inventory_national_sources(args)
    length(args) == 5 || error("Usage: julia --project=. scripts/inventory_national_sources.jl DATA_ROOT SOURCE_SNAPSHOT AUDIT_DATE FIRST_YEAR LAST_YEAR")
    root = realpath(args[1])
    snapshot, audit_date = string.(Date.(args[2:3]))
    first_year, last_year = parse.(Int,args[4:5])
    first_year <= last_year || error("Invalid year range")
    repo = realpath(joinpath(@__DIR__,".."))
    (root == repo || startswith(root,repo*"/")) && error("Data must live outside the repository")
    manifest_path = joinpath(repo,"sources","noaa-storm-events-$snapshot.toml")
    manifest = TOML.parsefile(manifest_path)
    selected = [f for f in manifest["files"] if get(f,"table","")=="details" && first_year <= f["year"] <= last_year]
    length(selected) == last_year-first_year+1 || error("Missing annual source files")
    paths = [joinpath(root,f["path"]) for f in selected]
    quote_sql(s) = "'"*replace(String(s),"'"=>"''")*"'"
    path_sql = "["*join(quote_sql.(paths),",")*"]"
    con = DuckDB.connect(DuckDB.DB())
    q(sql) = DuckDB.execute(con,sql)
    asdict(row) = Dict(string(k)=>(ismissing(v) ? "" : v) for(k,v) in pairs(row))
    rows(sql) = [asdict(r) for r in Tables.rows(q(sql))]
    q("SET memory_limit='3GB'")
    q("SET threads=2")
    q("""CREATE TEMP TABLE r AS SELECT YEAR,EVENT_ID,EPISODE_ID,STATE,WFO,SOURCE,
        EVENT_NARRATIVE,EPISODE_NARRATIVE FROM read_csv($path_sql,all_varchar=true,
        union_by_name=true,strict_mode=false,ignore_errors=false)""")
    summary = only(rows("""SELECT count(*) AS rows,count(DISTINCT EVENT_ID) AS events,
        count(DISTINCT EPISODE_ID) AS episodes,
        count(*) FILTER(WHERE length(coalesce(EVENT_NARRATIVE,''))>0) AS rows_with_event_narrative,
        count(*) FILTER(WHERE length(coalesce(EPISODE_NARRATIVE,''))>0) AS rows_with_episode_narrative,
        count(*) FILTER(WHERE upper(trim(SOURCE))='NEWSPAPER') AS newspaper_source_rows,
        count(*) FILTER(WHERE upper(trim(SOURCE))='BROADCAST MEDIA') AS broadcast_source_rows,
        count(*) FILTER(WHERE upper(trim(SOURCE))='SOCIAL MEDIA') AS social_media_source_rows,
        count(*) FILTER(WHERE SOURCE IS NULL OR trim(SOURCE)='') AS missing_source_rows FROM r"""))
    by_year = rows("""SELECT YEAR,count(*) AS rows,
        count(*) FILTER(WHERE length(coalesce(EVENT_NARRATIVE,''))>0) AS with_event_narrative,
        count(*) FILTER(WHERE length(coalesce(EPISODE_NARRATIVE,''))>0) AS with_episode_narrative
        FROM r GROUP BY YEAR ORDER BY YEAR""")
    # Independently reconcile source record starts without dropping malformed CSV rows.
    record_start = r"(?m)^\"?\d{6}\"?,[^,\r\n]*,[^,\r\n]*,\"?\d{6}\"?,[^,\r\n]*,[^,\r\n]*,\"?\d+\"?,\"?\d+\"?,"
    for f in selected
        raw = open(joinpath(root,f["path"])) do io
            read(GzipDecompressorStream(io),String)
        end
        header = replace(first(split(raw,'\n';limit=2)),"\""=>"")
        split(header,',')[9] == "STATE" || error("Unexpected source column order")
        raw_count = count(_->true,eachmatch(record_start,raw))
        year_row = only(filter(r -> r["YEAR"]==string(f["year"]),by_year))
        year_row["raw_record_headers"] = raw_count
        year_row["rows"] == raw_count || error("National row count failed reconciliation in $(f["year"])")
    end
    q("""CREATE TEMP TABLE refs AS WITH narratives AS (
        SELECT YEAR,EVENT_ID,EPISODE_ID,STATE,WFO,SOURCE,'EVENT_NARRATIVE' AS narrative_field,EVENT_NARRATIVE AS text FROM r
        UNION ALL
        SELECT YEAR,EVENT_ID,EPISODE_ID,STATE,WFO,SOURCE,'EPISODE_NARRATIVE',EPISODE_NARRATIVE FROM r
        ) SELECT YEAR,EVENT_ID,EPISODE_ID,STATE,WFO,SOURCE,narrative_field,
        unnest(regexp_extract_all(coalesce(text,''),'https?://[^[:space:]|<>\"'']+',0,'i')) AS url_raw
        FROM narratives""")
    reference_summary = only(rows("""SELECT count(*) AS reference_occurrences,
        count(DISTINCT EVENT_ID) AS citing_events,count(DISTINCT EPISODE_ID) AS citing_episodes,
        count(DISTINCT url_raw) AS distinct_raw_urls FROM refs"""))
    hosts = rows("""SELECT lower(regexp_extract(url_raw,'https?://([^/]+)',1,'i')) AS hostname,
        count(DISTINCT url_raw) AS distinct_urls,count(DISTINCT EVENT_ID) AS citing_events
        FROM refs GROUP BY hostname ORDER BY distinct_urls DESC,hostname""")
    output_dir = joinpath(root,"source-assessments",audit_date,"national-reports")
    mkpath(output_dir)
    output_path = joinpath(output_dir,"noaa-explicit-references-$first_year-$last_year.csv")
    q("COPY (SELECT * FROM refs ORDER BY YEAR,EVENT_ID,narrative_field,url_raw) TO $(quote_sql(output_path)) (HEADER,FORMAT CSV)")
    digest(p) = bytes2hex(open(sha256,p))
    report = Dict("audit_version"=>"v1", "audit_date"=>audit_date,"source_snapshot"=>snapshot,
        "scope"=>"All US Storm Events reporting areas; no state, hazard, severity or source-category filter",
        "first_year"=>first_year,"last_year"=>last_year,"julia_version"=>string(VERSION),
        "script_sha256"=>digest(@__FILE__),"noaa_manifest_sha256"=>digest(manifest_path),
        "summary"=>summary,"by_year"=>by_year,"references"=>reference_summary,"reference_hosts"=>hosts,
        "derived_files"=>[Dict("path"=>relpath(output_path,root),"bytes"=>filesize(output_path),"sha256"=>digest(output_path))],
        "limitations"=>[
            "These are counts of available narratives and literal HTTP URL references, not counts of usable training examples or recovered source documents.",
            "Named outlets and bare domains without HTTP schemes are not reconstructed by this inventory; distinct raw URL spellings are not deduplicated document identities.",
            "Reference URLs can point to non-news material; availability and reuse rights have not been verified.",
            "Episode narratives repeat across event rows. Keep episodes together when splitting any later training and validation sets.",
            "Official narratives are written within the record-production process; agreement with their structured fields does not establish independent validation on journalism.",
            "No narratives, hazard measurements or source references from this inventory have been fed to an extraction model or used to filter the news experiment."
        ])
    destination = joinpath(repo,"sources","national-noaa-source-inventory-$audit_date.toml")
    open(io->TOML.print(io,report;sorted=true),destination,"w")
    println("National NOAA rows: ",summary["rows"],"; nonempty event narratives: ",summary["rows_with_event_narrative"])
    println("Literal HTTP URL references: ",reference_summary["distinct_raw_urls"]," distinct raw strings")
    println("Manifest: ",destination)
end

abspath(PROGRAM_FILE)==(@__FILE__) && inventory_national_sources(ARGS)
