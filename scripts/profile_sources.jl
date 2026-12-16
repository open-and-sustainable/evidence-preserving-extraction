#!/usr/bin/env julia
using CodecZlib, Dates, DuckDB, SHA, Tables, TOML

sqlquote(s) = "'" * replace(String(s), "'" => "''") * "'"
sqlpaths(paths) = "[" * join(sqlquote.(paths), ",") * "]"
asdict(row) = Dict(string(k) => (ismissing(v) ? "" : v isa Int128 ? Int(v) : v) for (k, v) in pairs(row))

function main(args)
    length(args) == 2 || error("Usage: julia --project=. scripts/profile_sources.jl DATA_ROOT SNAPSHOT_DATE")
    root = abspath(args[1])
    snapshot = string(Date(args[2]))
    repo = normpath(joinpath(@__DIR__, ".."))
    noaa_manifest = TOML.parsefile(joinpath(repo, "sources", "noaa-storm-events-$snapshot.toml"))
    news_manifest = TOML.parsefile(joinpath(repo, "sources", "latimes-$snapshot.toml"))
    config_path = joinpath(repo, "config", "sources.toml")
    config = TOML.parsefile(config_path)
    first_year = config["study"]["first_year"]
    last_year = config["study"]["last_year"]
    state = config["study"]["state_name"]
    window = "$first_year-$last_year"
    noaa_paths = [joinpath(root, f["path"]) for f in noaa_manifest["files"] if get(f, "table", "") == "details" && first_year <= f["year"] <= last_year]
    news_paths = [joinpath(root, f["path"]) for f in news_manifest["files"] if endswith(f["path"], ".parquet")]
    con = DuckDB.connect(DuckDB.DB())
    query(sql) = DuckDB.execute(con, sql)
    query("SET memory_limit='2GB'")
    query("SET threads=2")
    query("SET temp_directory='/tmp/weather-extremes-profile'")
    query("""
        CREATE TEMP TABLE noaa AS
        SELECT YEAR, EPISODE_ID, EVENT_ID, STATE, CZ_TYPE, CZ_FIPS, CZ_NAME,
               BEGIN_YEARMONTH, BEGIN_DAY, BEGIN_TIME, END_YEARMONTH, END_DAY, END_TIME,
               CZ_TIMEZONE, DEATHS_DIRECT, DEATHS_INDIRECT, INJURIES_DIRECT, INJURIES_INDIRECT,
               DAMAGE_PROPERTY, DAMAGE_CROPS, SOURCE
        FROM read_csv($(sqlpaths(noaa_paths)), all_varchar=true, union_by_name=true, strict_mode=false, ignore_errors=false)
        WHERE STATE=$(sqlquote(state))
    """)
    # Preserve source-coded values in this audit export; canonical ingestion is a separate step.
    noaa_output = joinpath(root, "noaa-storm-events", snapshot, "california-$window.csv")
    query("COPY (SELECT * FROM noaa ORDER BY YEAR, EPISODE_ID, EVENT_ID) TO $(sqlquote(noaa_output)) (HEADER, FORMAT CSV)")
    noaa_by_year = [asdict(r) for r in Tables.rows(query("""
        SELECT CAST(YEAR AS INTEGER) AS year, count(*) AS records,
               count(DISTINCT NULLIF(EPISODE_ID,'')) AS episodes,
               count(*) FILTER (WHERE CZ_TYPE='C') AS county_records,
               count(*) FILTER (WHERE CZ_TYPE='Z') AS zone_records,
               count(*) FILTER (WHERE COALESCE(TRY_CAST(DEATHS_DIRECT AS INTEGER),0)>0
                                   OR COALESCE(TRY_CAST(DEATHS_INDIRECT AS INTEGER),0)>0) AS records_with_deaths
        FROM noaa GROUP BY YEAR ORDER BY YEAR
    """))]
    # Independently count California records before CSV quote handling. The first
    # eight source columns are scalar identifiers/times; STATE is column nine.
    # This catches silent row loss or changed state attribution during recovery.
    state_pattern = Regex("(?m)^(?:[^,\\r\\n]*,){8}\\\"?" * state * "\\\"?,")
    for path in noaa_paths
        raw = open(path) do io
            read(GzipDecompressorStream(io), String)
        end
        header = replace(first(split(raw, '\n'; limit=2)), "\""=>"")
        split(header, ',')[9] == "STATE" || error("Unexpected NOAA column order")
        source_year = parse(Int, match(r"_d(\d{4})", path)[1])
        count_raw = count(_ -> true, eachmatch(state_pattern, raw))
        row = only(filter(r -> r["year"] == source_year, noaa_by_year))
        row["raw_record_headers"] = count_raw
        row["records"] == count_raw || error("NOAA California row count differs from raw record count in $source_year")
    end
    noaa_sources = [asdict(r) for r in Tables.rows(query("SELECT COALESCE(SOURCE,'') AS source, count(*) AS records FROM noaa GROUP BY SOURCE ORDER BY records DESC"))]
    noaa_integrity = asdict(only(Tables.rows(query("""
        SELECT count(*) AS records, count(DISTINCT EVENT_ID) AS distinct_event_ids,
               count(DISTINCT NULLIF(EPISODE_ID,'')) AS distinct_episode_ids,
               count(*) FILTER (WHERE TRY_CAST(EVENT_ID AS BIGINT) IS NULL) AS missing_or_invalid_event_ids,
               count(*) FILTER (WHERE CZ_TYPE IS NULL OR CZ_TYPE NOT IN ('C','Z','M')) AS invalid_geographic_types
        FROM noaa
    """))))
    noaa_integrity["missing_or_invalid_event_ids"] == 0 || error("Invalid NOAA event identifiers")
    noaa_integrity["invalid_geographic_types"] == 0 || error("Invalid NOAA geography fields")
    news_path_sql = sqlpaths(news_paths)
    query("CREATE VIEW news_raw AS SELECT * FROM read_parquet($news_path_sql, filename=true, file_row_number=true)")
    query("CREATE VIEW news AS SELECT * FROM news_raw WHERE dateTime >= TIMESTAMP '$first_year-01-01' AND dateTime < TIMESTAMP '$(last_year+1)-01-01'")
    news_by_year = [asdict(r) for r in Tables.rows(query("""
        SELECT year(dateTime) AS year, count(*) AS articles,
               count(DISTINCT CAST(dateTime AS DATE)) AS publication_days,
               count(DISTINCT month(dateTime)) AS publication_months,
               count(DISTINCT url) AS distinct_urls,
               min(length(text)) AS minimum_text_characters,
               CAST(median(length(text)) AS INTEGER) AS median_text_characters,
               count(*) FILTER (WHERE length(text)<200) AS articles_below_200_characters
        FROM news GROUP BY year(dateTime) ORDER BY year
    """))]
    summary = asdict(only(Tables.rows(query("""
        SELECT count(*) AS articles, count(DISTINCT url) AS distinct_urls,
               count(*) FILTER (WHERE url NOT LIKE 'https://www.latimes.com/%' AND url NOT LIKE 'http://www.latimes.com/%') AS urls_outside_expected_host,
               count(*) FILTER (WHERE text IS NULL OR text='') AS empty_bodies,
               count(*) FILTER (WHERE title IS NULL OR title='') AS empty_titles,
               count(*) FILTER (WHERE regexp_matches(url, '[0-9]{4}-[0-9]{2}-[0-9]{2}')) AS urls_with_iso_date,
               count(*) FILTER (WHERE regexp_matches(url, '[0-9]{4}-[0-9]{2}-[0-9]{2}')
                   AND regexp_extract(url, '[0-9]{4}-[0-9]{2}-[0-9]{2}') <> strftime(dateTime,'%Y-%m-%d')) AS url_metadata_date_disagreements,
               min(dateTime)::VARCHAR AS first_publication, max(dateTime)::VARCHAR AS last_publication
        FROM news
    """))))
    for field in ("first_publication", "last_publication")
        summary[field] = replace(summary[field], ' '=>'T')
    end
    url_date_offsets = [asdict(r) for r in Tables.rows(query("""
        WITH dates AS (
            SELECT CAST(dateTime AS DATE) AS metadata_date,
                   TRY_CAST(regexp_extract(url,'[0-9]{4}-[0-9]{2}-[0-9]{2}') AS DATE) AS url_date
            FROM news WHERE regexp_matches(url,'[0-9]{4}-[0-9]{2}-[0-9]{2}')
        ), offsets AS (
            SELECT date_diff('day',url_date,metadata_date) AS days FROM dates
        )
        SELECT CASE WHEN days IS NULL THEN 'unparseable_url_date'
                    WHEN days BETWEEN -1 AND 1 THEN CAST(days AS VARCHAR)
                    ELSE 'outside_one_day' END AS metadata_minus_url_days,
               count(*) AS articles
        FROM offsets GROUP BY metadata_minus_url_days ORDER BY metadata_minus_url_days
    """))]
    raw_summary = asdict(only(Tables.rows(query("SELECT count(*) AS rows, count(*) FILTER (WHERE dateTime IS NULL) AS null_dates FROM news_raw"))))
    downloaded_by_year = [asdict(r) for r in Tables.rows(query("""
        SELECT year(dateTime) AS year, count(*) AS articles,
               count(DISTINCT CAST(dateTime AS DATE)) AS publication_days
        FROM news_raw GROUP BY year ORDER BY year
    """))]
    # Save a deterministic check sample outside the repo, without weather or damage screening.
    sample_path = joinpath(root, "news", "latimes", snapshot, "structure-sample.jsonl")
    query("""
        COPY (
            WITH picked AS (
                SELECT filename,file_row_number FROM (
                    SELECT filename,file_row_number,
                           row_number() OVER (PARTITION BY year(dateTime) ORDER BY md5(url),url,filename,file_row_number) AS sample_rank
                    FROM news
                ) WHERE sample_rank<=3
            )
            SELECT n.title,n.url,n.dateTime,n.text FROM news n
            JOIN picked USING(filename,file_row_number)
            ORDER BY n.dateTime,n.url
        ) TO $(sqlquote(sample_path)) (FORMAT JSON)
    """)
    output = Dict("snapshot_date" => snapshot, "region" => "California",
                  "first_year" => first_year, "last_year" => last_year,
                  "config_version" => config["version"], "config_sha256" => bytes2hex(open(sha256,config_path)),
                  "julia_version" => string(VERSION), "profile_script_sha256" => bytes2hex(open(sha256, @__FILE__)),
                  "noaa_manifest_sha256" => bytes2hex(open(sha256, joinpath(repo, "sources", "noaa-storm-events-$snapshot.toml"))),
                  "news_manifest_sha256" => bytes2hex(open(sha256, joinpath(repo, "sources", "latimes-$snapshot.toml"))),
                  "news_summary" => summary, "downloaded_news_summary" => raw_summary,
                  "url_date_offsets" => url_date_offsets,
                  "downloaded_news_by_year" => downloaded_by_year,
                  "noaa_by_year" => noaa_by_year, "news_by_year" => news_by_year,
                  "noaa_reporting_sources" => noaa_sources,
                  "noaa_integrity" => noaa_integrity,
                  "noaa_csv_parser" => "DuckDB all_varchar=true, union_by_name=true, strict_mode=false, ignore_errors=false; permits unescaped interior quotes in original NOAA strings without skipping rows",
                  "limitations" => [
                      "Outlet location is not article-event location; the article pool includes national and foreign coverage.",
                      "Year/month/day counts measure observed coverage, not archive completeness or weather recall.",
                      "Article body extraction can retain related-story text; freeze a cleaning policy before extraction.",
                      "Raw publication timestamps have no explicit timezone; do not silently label them UTC.",
                      "URL dates and publication metadata can disagree; their offsets are recorded, without treating either as corrected ground truth.",
                      "164116 records in the full source have no date and cannot be assigned to the study period; they are outside the downloaded shards.",
                      "No study topic, confidence, hazard or damage-magnitude filters applied.",
                      "NOAA county and NWS-zone rows remain separate; no episode totals assembled.",
                      "Source-coded damages are preserved in the audit CSV; this is not yet the canonical ingest."
                  ],
                  "derived_files" => [
                      Dict("path"=>relpath(noaa_output,root), "sha256"=>bytes2hex(open(sha256,noaa_output)), "bytes"=>filesize(noaa_output)),
                      Dict("path"=>relpath(sample_path,root), "sha256"=>bytes2hex(open(sha256,sample_path)), "bytes"=>filesize(sample_path))])
    output_path = joinpath(repo, "sources", "coverage-$snapshot.toml")
    open(io -> TOML.print(io, output; sorted=true), output_path, "w")
    println("NOAA California rows: ", sum(r["records"] for r in noaa_by_year))
    println("News articles in $window: ", summary["articles"])
    println("Coverage report: ", output_path)
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
