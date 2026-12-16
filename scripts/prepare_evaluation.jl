#!/usr/bin/env julia
using Dates, DuckDB, JSON3, SHA, Tables, TOML
include(joinpath(@__DIR__,"..","src","EvaluationPreparation.jl"))
using .EvaluationPreparation

const PREPARATION_REPO=normpath(joinpath(@__DIR__,".."))
sqlquote(s)="'"*replace(String(s),"'"=>"''")*"'"
digest(path)=bytes2hex(open(sha256,path))
rowdict(row)=Dict(string(k)=>(ismissing(v) ? nothing : v) for (k,v) in pairs(row))
write_jsonl(path,rows)=open(io->foreach(r->(JSON3.write(io,r);write(io,'\n')),rows),path,"w")

function csvrow(io,values)
    println(io,join([isnothing(v) ? "" : "\""*replace(string(v),"\""=>"\"\"")*"\"" for v in values],","))
end

function prepare_evaluation(args)
    length(args) in (1,2) || error("Usage: julia --project=. scripts/prepare_evaluation.jl DATA_ROOT [PREPARATION_CONFIG]")
    root=realpath(args[1])
    (root==PREPARATION_REPO || startswith(root,PREPARATION_REPO*"/")) && error("Data must live outside the repo")
    config_path=length(args)==2 ? abspath(args[2]) : joinpath(PREPARATION_REPO,"config/preparation-v1.toml")
    config=TOML.parsefile(config_path)
    config["language"]=="en" || error("Current experiment is English only")
    source_config_path=joinpath(PREPARATION_REPO,config["source_config"])
    source_config=TOML.parsefile(source_config_path)
    snapshot=config["source_snapshot"]
    first_year,last_year=source_config["study"]["first_year"],source_config["study"]["last_year"]
    manifest_path=joinpath(PREPARATION_REPO,config["manifest_path"])
    destination=joinpath(root,config["output_directory"])
    if isdir(destination)
        isfile(manifest_path) || error("Output exists without its manifest; use a new output directory/version")
        old=TOML.parsefile(manifest_path)
        old["preparation_config_sha256"]==digest(config_path) || error("Preparation config changed; use a new output directory/version")
        old["preparation_script_sha256"]==digest(@__FILE__) || error("Preparation script changed; use a new output directory/version")
        old["preparation_module_sha256"]==digest(joinpath(PREPARATION_REPO,"src/EvaluationPreparation.jl")) || error("Preparation module changed; use a new output directory/version")
        for f in old["derived_files"]
            p=joinpath(root,f["path"])
            filesize(p)==f["bytes"] && digest(p)==f["sha256"] || error("Prepared file failed integrity check: $p")
        end
        println("Verified existing prepared material; no sampling or output was changed.")
        return
    end
    noaa_manifest_path=joinpath(PREPARATION_REPO,"sources/noaa-storm-events-$snapshot.toml")
    news_manifest_path=joinpath(PREPARATION_REPO,"sources/latimes-$snapshot.toml")
    noaa_manifest,news_manifest=TOML.parsefile(noaa_manifest_path),TOML.parsefile(news_manifest_path)
    noaa_files=[f for f in noaa_manifest["files"] if get(f,"table","")=="details" && first_year<=f["year"]<=last_year]
    news_files=[f for f in news_manifest["files"] if endswith(f["path"],".parquet")]
    for f in [noaa_files;news_files]
        path=joinpath(root,f["path"])
        filesize(path)==f["bytes"] || error("Source size mismatch: $path")
        if config["integrity"]["verify_source_sha256"]
            digest(path)==f["sha256"] || error("Source checksum mismatch: $path")
        end
    end
    println("Verified ",length(noaa_files)," NOAA annual files and ",length(news_files)," news shards.")
    mkpath(dirname(destination))
    mktempdir(dirname(destination);prefix="prepare-") do temporary
        con=DuckDB.connect(DuckDB.DB())
        q(sql)=DuckDB.execute(con,sql)
        dictrows(sql)=[rowdict(r) for r in Tables.rows(q(sql))]
        pathsql(files)="["*join((sqlquote(joinpath(root,f["path"])) for f in files),",")*"]"
        q("SET memory_limit='3GB'")
        q("SET threads=2")
        q("SET temp_directory=$(sqlquote(joinpath(temporary,"duckdb-spill")))")
        q("""CREATE TEMP TABLE raw_ref AS SELECT YEAR,EPISODE_ID,EVENT_ID,STATE,STATE_FIPS,
            CZ_TYPE,CZ_FIPS,CZ_NAME,BEGIN_YEARMONTH,BEGIN_DAY,BEGIN_TIME,
            END_YEARMONTH,END_DAY,END_TIME,CZ_TIMEZONE,DEATHS_DIRECT,DEATHS_INDIRECT,
            INJURIES_DIRECT,INJURIES_INDIRECT,DAMAGE_PROPERTY,DAMAGE_CROPS,SOURCE,
            BEGIN_LOCATION,END_LOCATION,EVENT_NARRATIVE,filename
            FROM read_csv($(pathsql(noaa_files)),all_varchar=true,union_by_name=true,
                strict_mode=false,ignore_errors=false,filename=true)
            WHERE STATE=$(sqlquote(source_config["study"]["state_name"]))""")
        raw_rows=dictrows("SELECT * FROM raw_ref ORDER BY YEAR,EPISODE_ID,EVENT_ID")
        expected=TOML.parsefile(joinpath(PREPARATION_REPO,"sources/coverage-$snapshot.toml"))["noaa_integrity"]["records"]
        length(raw_rows)==expected || error("NOAA row count differs from acquisition audit")
        length(unique(r["EVENT_ID"] for r in raw_rows))==length(raw_rows) || error("Duplicate NOAA event IDs")
        fields=config["sampling"]["fields"]
        references=Dict{String,Any}[]
        episode_spans=Dict{String,Vector{Tuple{Union{Nothing,Date},Union{Nothing,Date}}}}()
        counties=sort!(unique(String(r["CZ_NAME"]) for r in raw_rows if r["CZ_TYPE"]=="C" && !isnothing(r["CZ_NAME"])))
        for raw in raw_rows
            begin_time=local_time(raw["BEGIN_YEARMONTH"],raw["BEGIN_DAY"],raw["BEGIN_TIME"])
            end_time=local_time(raw["END_YEARMONTH"],raw["END_DAY"],raw["END_TIME"])
            begin_date=isnothing(begin_time.value) ? nothing : Date(begin_time.value)
            end_date=isnothing(end_time.value) ? nothing : Date(end_time.value)
            episode=String(raw["EPISODE_ID"])
            push!(get!(episode_spans,episode,Tuple{Union{Nothing,Date},Union{Nothing,Date}}[]),(begin_date,end_date))
            normal=Dict{String,Any}()
            for field in ("DEATHS_DIRECT","DEATHS_INDIRECT","INJURIES_DIRECT","INJURIES_INDIRECT")
                normal[lowercase(field)]=parse_count(raw[field])
            end
            for (name,direct,indirect) in (("deaths_total","deaths_direct","deaths_indirect"),("injuries_total","injuries_direct","injuries_indirect"))
                a,b=normal[direct],normal[indirect]
                normal[name]=if a.status=="unparsed" || b.status=="unparsed"
                    (value=nothing,status="unparsed")
                elseif isnothing(a.value) || isnothing(b.value)
                    (value=nothing,status="missing_component")
                else
                    (value=Base.checked_add(a.value,b.value),status="reported")
                end
            end
            normal["damage_property_usd_cents"]=parse_damage(raw["DAMAGE_PROPERTY"])
            normal["damage_crops_usd_cents"]=parse_damage(raw["DAMAGE_CROPS"])
            narrative=something(raw["EVENT_NARRATIVE"],"")
            source_file=relpath(pop!(raw,"filename"),root)
            push!(references,Dict("event_id"=>String(raw["EVENT_ID"]),"episode_id"=>episode,
                "source_file"=>source_file,"source_year"=>parse(Int,raw["YEAR"]),"raw"=>raw,
                "normalized"=>normal,"begin_local"=>isnothing(begin_time.value) ? nothing : string(begin_time.value),
                "end_local"=>isnothing(end_time.value) ? nothing : string(end_time.value),
                "begin_date"=>isnothing(begin_date) ? nothing : string(begin_date),
                "end_date"=>isnothing(end_date) ? nothing : string(end_date),
                "date_parse_status"=>[begin_time.status,end_time.status],
                "timezone_as_reported"=>raw["CZ_TIMEZONE"],"administrative_type"=>raw["CZ_TYPE"],
                "administrative_code_as_reported"=>raw["CZ_FIPS"],"administrative_name_as_reported"=>raw["CZ_NAME"],
                "place_hints"=>place_hints(raw,counties,config["news"]),
                "narrative_sha256"=>bytes2hex(sha256(narrative)),
                "narrative_copy_hash"=>bytes2hex(sha256(normalized_copy_text(narrative))),
                "has_narrative"=>!isempty(strip(narrative))))
        end
        cutoff=Date(config["split"]["cutoff"])
        guard=config["split"]["guard_days"]
        inspected=Set(config["split"]["previously_inspected_episode_ids"])
        partitions=Dict(id=>episode_partition(spans,cutoff,guard;inspected=id in inspected) for(id,spans) in episode_spans)
        copy_partitions=Dict{String,Set{String}}()
        for r in references
            r["partition"]=partitions[r["episode_id"]]
            if r["has_narrative"]
                push!(get!(copy_partitions,r["narrative_copy_hash"],Set{String}()),r["partition"])
            end
        end
        bad_copies=Set(k for(k,v) in copy_partitions if ("development" in v && "evaluation" in v) || "inspection_only" in v)
        cutoffs=Dict(field=>positive_cutoffs([r["normalized"][field].value for r in references],config["sampling"]["positive_buckets"]) for field in fields)
        for r in references
            r["buckets"]=Dict(field=>magnitude_bucket(r["normalized"][field],cutoffs[field]) for field in fields)
            r["narrative_eligible"]=r["has_narrative"] && !(r["narrative_copy_hash"] in bad_copies) && r["partition"] in ("development","evaluation")
        end
        selected=Dict(p=>select_episodes(references,fields,p,config["sampling"][p*"_episodes_per_field_bucket"],config["sampling"]["salt"]) for p in ("development","evaluation"))
        for r in references
            r["sampled_episode"]=r["partition"] in keys(selected) && r["episode_id"] in selected[r["partition"]]
        end
        println("Prepared ",length(references)," reference rows in ",length(partitions)," whole episodes.")
        write_jsonl(joinpath(temporary,"references.jsonl"),references)
        open(joinpath(temporary,"reference-metadata.csv"),"w") do io
            csvrow(io,["event_id","episode_id","partition","begin_date","end_date","sampled_episode","has_narrative","narrative_eligible"])
            for r in references
                csvrow(io,[r[k] for k in ("event_id","episode_id","partition","begin_date","end_date","sampled_episode","has_narrative","narrative_eligible")])
            end
        end
        open(joinpath(temporary,"place-hints.csv"),"w") do io
            csvrow(io,["event_id","hint"])
            for r in references,hint in r["place_hints"]
                csvrow(io,[r["event_id"],hint])
            end
        end
        open(joinpath(temporary,"narrative-copies.csv"),"w") do io
            csvrow(io,["body_copy_hash","partition"])
            for r in references
                r["has_narrative"] && csvrow(io,[r["narrative_copy_hash"],r["partition"]])
            end
        end
        for partition in ("development","evaluation")
            mkpath(joinpath(temporary,partition))
            inputs=Any[]
            sidecar=Any[]
            for r in references
                r["partition"]==partition && r["sampled_episode"] && r["narrative_eligible"] || continue
                id="noaa-"*stable_rank(snapshot,r["event_id"])
                push!(inputs,Dict("document_id"=>id,"genre"=>"noaa_event_narrative","text"=>r["raw"]["EVENT_NARRATIVE"]))
                push!(sidecar,Dict("document_id"=>id,"event_id"=>r["event_id"],"episode_id"=>r["episode_id"],"text_sha256"=>r["narrative_sha256"],"reference_link"=>"source_row_provenance_scope_still_requires_check"))
            end
            # Exact copies within a partition run once; every source-row link is retained.
            keep=Dict{String,Any}()
            idmap=Dict{String,String}()
            for input in inputs
                hash=bytes2hex(sha256(input["text"]))
                if !haskey(keep,hash)
                    keep[hash]=input
                end
                idmap[input["document_id"]]=keep[hash]["document_id"]
            end
            for link in sidecar
                link["original_document_id"]=link["document_id"]
                link["document_id"]=idmap[link["document_id"]]
            end
            write_jsonl(joinpath(temporary,partition,"report-inputs.jsonl"),sort!(collect(values(keep));by=r->r["document_id"]))
            write_jsonl(joinpath(temporary,partition,"report-links.jsonl"),sidecar)
        end
        # Index source news without collecting or inspecting held-out document content.
        all_hints=sort!(unique(h for r in references for h in r["place_hints"]))
        start_guard=string(cutoff-Day(guard))
        end_guard=string(cutoff+Day(guard))
        inspected_keys=url_key.(config["split"]["previously_inspected_article_urls"])
        inspected_sql="("*join(sqlquote.(inspected_keys),",")*")"
        cache=nothing
        cache_manifest=get(ENV,"WEATHER_EXTREMES_NEWS_INDEX_CACHE","")
        if !isempty(cache_manifest)
            cached=TOML.parsefile(cache_manifest)
            cached["version"]=="preparation-v1" || error("Only the verified original news-index cache is supported")
            cached["source_config_sha256"]==digest(source_config_path) || error("Cached source configuration changed")
            cached["news_manifest_sha256"]==digest(news_manifest_path) || error("Cached news source changed")
            cached["noaa_manifest_sha256"]==digest(noaa_manifest_path) || error("Cached reference source changed")
            cached["split"]==config["split"] || error("Cached split changed")
            cached["julia_version"]==string(VERSION) || error("Cached Julia version changed")
            cached["project_sha256"]==digest(joinpath(PREPARATION_REPO,"Project.toml")) || error("Cached dependencies changed")
            cached["julia_manifest_sha256"]==digest(joinpath(PREPARATION_REPO,"Manifest.toml")) || error("Cached dependency versions changed")
            config["news"]["text_adapter"]=="title_blank_line_body_v1" || error("Cached text adapter changed")
            cache=Dict{String,String}()
            for name in ("news-index.parquet","news-place-hints.csv","place-hints.csv")
                file=only(filter(f->basename(f["path"])==name,cached["derived_files"]))
                path=joinpath(root,file["path"])
                filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Invalid cache file: $name")
                cache[name]=path
            end
            digest(cache["place-hints.csv"])==digest(joinpath(temporary,"place-hints.csv")) || error("Place hints changed; cache is not reusable")
            q("""CREATE TEMP TABLE news_index AS SELECT * EXCLUDE(partition),
                $(sqlquote(root*"/")) || source_shard AS filename FROM read_parquet($(sqlquote(cache["news-index.parquet"])))""")
            println("Reused verified news metadata and literal place-hit cache; reference labels and samples are recomputed.")
        else
        q("""CREATE TEMP TABLE news_index AS WITH source AS (
            SELECT filename,file_row_number,url,title,dateTime,text,
                regexp_replace(regexp_replace(url,'^https?://(www[.])?','','i'),'#.*\$','') AS url_key,
                CASE WHEN title IS NOT NULL AND title<>'' THEN title || '\n\n' || text ELSE text END AS input_text
            FROM read_parquet($(pathsql(news_files)),filename=true,file_row_number=true)
            WHERE dateTime>=TIMESTAMP '$first_year-01-01' AND dateTime<TIMESTAMP '$(last_year+1)-01-01'
            ) SELECT filename,file_row_number,url,title,dateTime,url_key,
                'news/latimes/$snapshot/raw/' || regexp_extract(filename,'[^/]+\$') AS source_shard,
                sha256($(sqlquote(source_config["news"]["revision"])) || ':' || regexp_extract(filename,'[^/]+\$') || ':' || CAST(file_row_number AS VARCHAR)) AS document_id,
                sha256(input_text) AS input_sha256,length(input_text) AS input_characters,
                sha256(trim(lower(regexp_replace(text,'[[:space:]]+',' ','g')))) AS body_copy_hash,
                CASE WHEN url_key IN $inspected_sql THEN 'inspection_only'
                     WHEN dateTime<TIMESTAMP '$start_guard' THEN 'development'
                     WHEN dateTime>=TIMESTAMP '$end_guard' THEN 'evaluation'
                     ELSE 'guard_band' END AS initial_partition
            FROM source""")
        end
        news_count=only(dictrows("SELECT count(*) AS n FROM news_index"))["n"]
        news_count==TOML.parsefile(joinpath(PREPARATION_REPO,"sources/coverage-$snapshot.toml"))["news_summary"]["articles"] || error("News count differs from acquisition audit")
        q("""CREATE TEMP TABLE bad_urls AS SELECT url_key FROM news_index GROUP BY url_key
            HAVING (count(*) FILTER(WHERE initial_partition='development')>0 AND count(*) FILTER(WHERE initial_partition='evaluation')>0)
                OR count(*) FILTER(WHERE initial_partition='inspection_only')>0""")
        q("""CREATE TEMP TABLE bad_bodies AS SELECT body_copy_hash FROM news_index GROUP BY body_copy_hash
            HAVING (count(*) FILTER(WHERE initial_partition='development')>0 AND count(*) FILTER(WHERE initial_partition='evaluation')>0)
                OR count(*) FILTER(WHERE initial_partition='inspection_only')>0""")
        q("""INSERT INTO bad_bodies SELECT DISTINCT n.body_copy_hash FROM news_index n
            JOIN read_csv($(sqlquote(joinpath(temporary,"narrative-copies.csv"))),all_varchar=true) r USING(body_copy_hash)
            WHERE (n.initial_partition='development' AND r.partition='evaluation')
               OR (n.initial_partition='evaluation' AND r.partition='development')
               OR r.partition='inspection_only'""")
        q("CREATE TEMP TABLE bad_body_keys AS SELECT DISTINCT body_copy_hash FROM bad_bodies")
        q("""CREATE TEMP TABLE news AS SELECT n.*,
            CASE WHEN initial_partition IN ('development','evaluation') AND
                (u.url_key IS NOT NULL OR b.body_copy_hash IS NOT NULL) THEN 'quarantine_cross_partition_copy'
                ELSE initial_partition END AS partition
            FROM news_index n LEFT JOIN bad_urls u USING(url_key) LEFT JOIN bad_body_keys b USING(body_copy_hash)""")
        println("Indexed ",news_count," complete news rows; matching ",length(all_hints)," literal place hints.")
        q("CREATE TEMP TABLE ref_meta AS SELECT * FROM read_csv($(sqlquote(joinpath(temporary,"reference-metadata.csv"))),all_varchar=true)")
        q("CREATE TEMP TABLE hints AS SELECT * FROM read_csv($(sqlquote(joinpath(temporary,"place-hints.csv"))),all_varchar=true)")
        news_hints_path=joinpath(temporary,"news-place-hints.csv")
        if !isnothing(cache)
            cp(cache["news-place-hints.csv"],news_hints_path)
        else
        matcher=compile_place_hints(all_hints)
        open(news_hints_path,"w") do io
            csvrow(io,["document_id","hint"])
            for (shard_number,f) in enumerate(news_files)
                path=joinpath(root,f["path"])
                result=q("""SELECT file_row_number,title,text FROM read_parquet($(sqlquote(path)),file_row_number=true)
                    WHERE dateTime>=TIMESTAMP '$first_year-01-01' AND dateTime<TIMESTAMP '$(last_year+1)-01-01'""")
                for row in Tables.rows(result)
                    title=ismissing(row.title) ? "" : row.title
                    hints_in_text=match_place_hints(matcher,all_hints,title*"\n\n"*row.text)
                    isempty(hints_in_text) && continue
                    id=bytes2hex(sha256(source_config["news"]["revision"]*":"*basename(path)*":"*string(row.file_row_number)))
                    for hint in hints_in_text
                        csvrow(io,[id,hint])
                    end
                end
                println("Place hints scanned in shard ",shard_number,"/",length(news_files),".")
                GC.gc()
            end
        end
        end
        q("CREATE TEMP TABLE news_hints AS SELECT * FROM read_csv($(sqlquote(news_hints_path)),all_varchar=true)")
        q("""CREATE TEMP TABLE candidates_before_copy AS SELECT DISTINCT n.document_id,r.event_id,r.episode_id,r.partition,
            n.partition=r.partition AS news_copy_eligible,
            h.hint,date_diff('day',CAST(r.begin_date AS DATE),CAST(n.dateTime AS DATE)) AS lag_days,
            CASE WHEN date_diff('day',CAST(r.begin_date AS DATE),CAST(n.dateTime AS DATE))<0 THEN 'minus_one'
                 WHEN date_diff('day',CAST(r.begin_date AS DATE),CAST(n.dateTime AS DATE))<=1 THEN 'days_0_1'
                 WHEN date_diff('day',CAST(r.begin_date AS DATE),CAST(n.dateTime AS DATE))<=7 THEN 'days_2_7'
                 WHEN date_diff('day',CAST(r.begin_date AS DATE),CAST(n.dateTime AS DATE))<=30 THEN 'days_8_30'
                 ELSE 'days_31_plus' END AS lag_bucket
            FROM news_hints h JOIN hints rh ON h.hint=rh.hint
            JOIN ref_meta r ON rh.event_id=r.event_id JOIN news n ON h.document_id=n.document_id AND n.initial_partition=r.partition
            WHERE CAST(n.dateTime AS DATE) BETWEEN CAST(r.begin_date AS DATE)+INTERVAL '$(config["news"]["first_publication_lag_days"]) day'
                AND CAST(r.end_date AS DATE)+INTERVAL '$(config["news"]["last_publication_lag_days"]) day'""")
        q("CREATE TEMP TABLE candidates AS SELECT * EXCLUDE(news_copy_eligible) FROM candidates_before_copy WHERE news_copy_eligible")
        quota=config["news"]["articles_per_episode_per_lag_bucket"]
        salt=sqlquote(config["sampling"]["salt"])
        q("""CREATE TEMP TABLE picked_pairs AS WITH unique_candidates AS (
            SELECT DISTINCT c.document_id,c.episode_id,c.partition,c.lag_bucket FROM candidates c
            JOIN ref_meta r ON c.event_id=r.event_id WHERE r.sampled_episode='true'
            ), ranked AS (SELECT *,row_number() OVER(PARTITION BY partition,episode_id,lag_bucket
                ORDER BY sha256($salt || document_id || episode_id || lag_bucket),document_id) AS sample_rank FROM unique_candidates)
            SELECT * FROM ranked WHERE sample_rank<=$quota""")
        q("""CREATE TEMP TABLE controls AS SELECT document_id,partition,'unscreened' AS role FROM (
            SELECT *,row_number() OVER(PARTITION BY partition,year(dateTime)
                ORDER BY sha256($salt || document_id || 'unscreened'),document_id) AS sample_rank
            FROM news WHERE partition IN ('development','evaluation'))
            WHERE sample_rank<=$(config["news"]["unscreened_articles_per_year"])""")
        q("""CREATE TEMP TABLE selected_news AS WITH picked AS (
            SELECT DISTINCT document_id,partition,'candidate' AS role FROM picked_pairs UNION ALL SELECT * FROM controls
            ), ids AS (SELECT document_id,partition,string_agg(DISTINCT role,',' ORDER BY role) AS roles FROM picked GROUP BY document_id,partition)
            SELECT n.*,ids.roles,min(n.document_id) OVER(PARTITION BY n.input_sha256) AS canonical_document_id
            FROM news n JOIN ids USING(document_id,partition)""")
        q("""CREATE TEMP TABLE news_links AS SELECT DISTINCT n.canonical_document_id AS document_id,
            c.document_id AS source_document_id,c.episode_id,c.event_id,c.partition,c.hint,c.lag_days,c.lag_bucket,
            'date_place_candidate_only' AS link_status
            FROM candidates c JOIN picked_pairs p USING(document_id,episode_id,partition,lag_bucket)
            JOIN selected_news n ON c.document_id=n.document_id""")
        # Only the selected complete documents are materialised; no reference values
        # or candidate metadata are placed in the model-input files.
        input_rows=q("""SELECT s.canonical_document_id AS document_id,s.partition,
            CASE WHEN n.title IS NOT NULL AND n.title<>'' THEN n.title || '\n\n' || n.text ELSE n.text END AS text
            FROM selected_news s JOIN read_parquet($(pathsql(news_files)),filename=true,file_row_number=true) n
                ON s.filename=n.filename AND s.file_row_number=n.file_row_number
            WHERE s.document_id=s.canonical_document_id ORDER BY s.partition,s.document_id""")
        news_inputs=Dict(p=>Any[] for p in ("development","evaluation"))
        for row in Tables.rows(input_rows)
            push!(news_inputs[row.partition],Dict("document_id"=>row.document_id,"genre"=>"news","text"=>row.text))
        end
        for partition in ("development","evaluation")
            write_jsonl(joinpath(temporary,partition,"news-inputs.jsonl"),news_inputs[partition])
            links=dictrows("SELECT * FROM news_links WHERE partition=$(sqlquote(partition)) ORDER BY document_id,episode_id,event_id,hint")
            write_jsonl(joinpath(temporary,partition,"news-candidate-links.jsonl"),links)
        end
        # Preserve the entire candidate index so no sample cutoff is irreversible.
        q("COPY (SELECT * EXCLUDE(filename) FROM news ORDER BY document_id) TO $(sqlquote(joinpath(temporary,"news-index.parquet"))) (FORMAT PARQUET,COMPRESSION ZSTD)")
        q("COPY (SELECT * FROM candidates ORDER BY partition,episode_id,event_id,document_id,hint) TO $(sqlquote(joinpath(temporary,"news-candidates.parquet"))) (FORMAT PARQUET,COMPRESSION ZSTD)")
        q("COPY (SELECT * FROM candidates_before_copy WHERE NOT news_copy_eligible ORDER BY partition,episode_id,event_id,document_id,hint) TO $(sqlquote(joinpath(temporary,"news-quarantined-candidates.parquet"))) (FORMAT PARQUET,COMPRESSION ZSTD)")
        selected_metadata=dictrows("SELECT * FROM selected_news ORDER BY canonical_document_id,document_id")
        for r in selected_metadata
            r["source_shard"]=relpath(pop!(r,"filename"),root)
            r["published_at_source"]=replace(string(pop!(r,"dateTime")),' '=>'T')
            r["publication_timezone"]="unspecified"
        end
        write_jsonl(joinpath(temporary,"selected-news-metadata.jsonl"),selected_metadata)
        candidate_events=Set(String(r["event_id"]) for r in dictrows("SELECT DISTINCT event_id FROM candidates"))
        candidate_events_before_copy=Set(String(r["event_id"]) for r in dictrows("SELECT DISTINCT event_id FROM candidates_before_copy"))
        picked_events=Set(String(r["event_id"]) for r in dictrows("SELECT DISTINCT event_id FROM news_links"))
        funnel=Any[]
        bucket_names=["missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:config["sampling"]["positive_buckets"]]...]
        for field in fields,bucket in bucket_names
            in_bucket=filter(r->r["buckets"][field]==bucket,references)
            entry=Dict{String,Any}("field"=>field,"bucket"=>bucket,"reference_rows"=>length(in_bucket),
                "rows_with_narrative"=>count(r->r["has_narrative"],in_bucket))
            for partition in ("development","evaluation")
                subset=filter(r->r["partition"]==partition,in_bucket)
                entry[partition*"_rows"]=length(subset)
                entry[partition*"_sampled_rows"]=count(r->r["sampled_episode"],subset)
                entry[partition*"_with_narrative"]=count(r->r["has_narrative"],subset)
                entry[partition*"_narrative_input_eligible"]=count(r->r["narrative_eligible"],subset)
                entry[partition*"_sampled_with_narrative_before_copy_check"]=count(r->r["sampled_episode"] && r["has_narrative"],subset)
                entry[partition*"_sampled_with_narrative"]=count(r->r["sampled_episode"] && r["narrative_eligible"],subset)
                entry[partition*"_with_place_hint"]=count(r->!isempty(r["place_hints"]),subset)
                entry[partition*"_with_candidate_news_before_copy_check"]=count(r->r["event_id"] in candidate_events_before_copy,subset)
                entry[partition*"_with_candidate_news"]=count(r->r["event_id"] in candidate_events,subset)
                entry[partition*"_sampled_with_candidate_news"]=count(r->r["sampled_episode"] && r["event_id"] in candidate_events,subset)
                entry[partition*"_with_selected_news"]=count(r->r["event_id"] in picked_events,subset)
            end
            entry["excluded_partition_rows"]=count(r->!(r["partition"] in ("development","evaluation")),in_bucket)
            push!(funnel,entry)
        end
        partitions_summary=Any[]
        for p in sort!(unique(r["partition"] for r in references))
            subset=filter(r->r["partition"]==p,references)
            push!(partitions_summary,Dict("partition"=>p,"reference_rows"=>length(subset),
                "episodes"=>length(unique(r["episode_id"] for r in subset)),"sampled_episodes"=>length(get(selected,p,Set{String}())),
                "sampled_rows"=>count(r->r["sampled_episode"],subset),
                "sampled_report_rows_with_input"=>count(r->r["sampled_episode"] && r["narrative_eligible"],subset)))
        end
        # Verify split invariants using metadata, without inspecting evaluation text.
        isempty(intersect(selected["development"],selected["evaluation"])) || error("An episode crossed partitions")
        overlap=only(dictrows("""SELECT count(*) AS n FROM selected_news d JOIN selected_news e
            ON d.body_copy_hash=e.body_copy_hash OR d.url_key=e.url_key
            WHERE d.partition='development' AND e.partition='evaluation'"""))["n"]
        overlap==0 || error("News copies crossed partitions")
        all_input_hashes=Dict(p=>Set{String}() for p in ("development","evaluation"))
        input_counts=Any[]
        for partition in ("development","evaluation"),genre in ("report","news")
            count=0
            for line in eachline(joinpath(temporary,partition,genre*"-inputs.jsonl"))
                input=JSON3.read(line)
                Set(String.(keys(input)))==Set(["document_id","genre","text"]) || error("Unexpected metadata in model input")
                push!(all_input_hashes[partition],bytes2hex(sha256(String(input["text"]))))
                count+=1
            end
            push!(input_counts,Dict("partition"=>partition,"genre"=>genre,"documents"=>count))
        end
        isempty(intersect(all_input_hashes["development"],all_input_hashes["evaluation"])) || error("Input text crossed partitions, including across genres")
        normalization_statuses=Any[]
        for field in fields
            for status in sort!(unique(r["normalized"][field].status for r in references))
                push!(normalization_statuses,Dict("field"=>field,"status"=>status,
                    "rows"=>count(r->r["normalized"][field].status==status,references)))
            end
        end
        news_summary=dictrows("SELECT partition,count(*) AS rows FROM news GROUP BY partition ORDER BY partition")
        news_sample=dictrows("SELECT partition,count(*) AS source_rows,count(DISTINCT canonical_document_id) AS input_documents,max(input_characters) AS longest_input_characters FROM selected_news GROUP BY partition ORDER BY partition")
        candidate_summary=only(dictrows("SELECT count(*) AS candidate_pairs,count(DISTINCT document_id) AS candidate_articles,count(DISTINCT episode_id) AS candidate_episodes FROM candidates"))
        candidate_before_copy_summary=only(dictrows("SELECT count(*) AS candidate_pairs,count(DISTINCT document_id) AS candidate_articles,count(DISTINCT episode_id) AS candidate_episodes FROM candidates_before_copy"))
        # DuckDB spill files are temporary and are not part of the published material.
        close(con)
        spill=joinpath(temporary,"duckdb-spill")
        isdir(spill) && rm(spill;recursive=true)
        files=Any[]
        for (directory,_,names) in walkdir(temporary),name in names
            path=joinpath(directory,name)
            push!(files,Dict("path"=>relpath(joinpath(destination,relpath(path,temporary)),root),"bytes"=>filesize(path),"sha256"=>digest(path)))
        end
        report=Dict("version"=>config["version"],"created_at_utc"=>string(now(UTC))*"Z","language"=>"en",
            "region"=>source_config["study"]["region"],"first_year"=>first_year,"last_year"=>last_year,
            "evaluation_status"=>config["split"]["evaluation_status"],"remaining_leakage_audit"=>config["split"]["remaining_leakage_audit"],
            "preparation_config_sha256"=>digest(config_path),"source_config_sha256"=>digest(source_config_path),
            "preparation_script_sha256"=>digest(@__FILE__),"preparation_module_sha256"=>digest(joinpath(PREPARATION_REPO,"src/EvaluationPreparation.jl")),
            "noaa_manifest_sha256"=>digest(noaa_manifest_path),"news_manifest_sha256"=>digest(news_manifest_path),
            "julia_version"=>string(VERSION),"project_sha256"=>digest(joinpath(PREPARATION_REPO,"Project.toml")),
            "julia_manifest_sha256"=>digest(joinpath(PREPARATION_REPO,"Manifest.toml")),
            "reused_news_index_cache_manifest"=>isempty(cache_manifest) ? "" : relpath(abspath(cache_manifest),PREPARATION_REPO),
            "reused_news_index_cache_manifest_sha256"=>isempty(cache_manifest) ? "" : digest(cache_manifest),
            "split"=>config["split"],"sampling"=>config["sampling"],"decile_cutoffs"=>cutoffs,
            "reference_partitions"=>partitions_summary,"news_partitions"=>news_summary,"news_sample"=>news_sample,
            "model_input_counts"=>input_counts,"reference_value_statuses"=>normalization_statuses,
            "candidate_retrieval"=>candidate_summary,"magnitude_funnel"=>funnel,"derived_files"=>sort!(files;by=f->f["path"]),
            "candidate_retrieval_before_copy_check"=>candidate_before_copy_summary,
            "checks"=>Dict("source_checksums_verified"=>config["integrity"]["verify_source_sha256"],"reference_row_count_reconciled"=>true,
                "selected_episode_overlap"=>0,"selected_news_url_or_body_overlap"=>overlap,"cross_genre_exact_input_overlap"=>0,
                "model_input_metadata_whitelist_checked"=>true,"model_calls"=>0),
            "limitations"=>[
                "No extraction, training, performance scoring or acceptance calibration has run.",
                "Place/date candidates are not confirmed matches. No reference values entered the model-input files.",
                "Place hints are literal retrieval aids, not a historical zone/county crosswalk. Missing hints and date-window effects remain in the magnitude funnel.",
                "The article pool includes unrelated, national and foreign reporting; controls are unscreened, not annotated negatives.",
                "NWS prose is a paired diagnostic genre and does not establish performance on journalism.",
                "Exact-copy/URL checks and temporal separation do not resolve every near duplicate, cross-office episode or historical reference. Final news scoring remains gated on the declared audit.",
                "Raw coded damages and count components are preserved; monetary units are exact nominal USD cents without inflation adjustment."
            ])
        mv(temporary,destination)
        open(io->TOML.print(io,report;sorted=true),manifest_path,"w")
        println("Prepared material: ",destination)
        println("Report: ",manifest_path)
        println("Reference partitions: ",JSON3.write(partitions_summary))
        println("News sample: ",JSON3.write(news_sample))
    end
end

abspath(PROGRAM_FILE)==(@__FILE__) && prepare_evaluation(ARGS)
