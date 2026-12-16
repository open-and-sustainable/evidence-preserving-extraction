#!/usr/bin/env julia
# Fix the development-money-v1 cohort and its input-size bounds before any inference.
# Pool: development news documents retrieved as candidates for development episodes,
# minus the development-full-v1 cohort. Selected: a dollar amount of damage or losses
# with a weather term nearby (patterns and window in the configuration). Records the
# magnitude buckets of the pool, the dollar-pattern documents and the selection. No
# tokenizer and no model call: bounds come from development-full-v4 native counts.
using Dates, DuckDB, JSON3, SHA, Tables, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
using .ExtractionContract, .PromptExperiment
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_development_money_v1.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-money-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const FIELDS=["deaths_total","injuries_total","damage_property_usd_cents","damage_crops_usd_cents"]
const BUCKETS=["missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
sqlquote(s)="'"*replace(s,"'"=>"''")*"'"
function prepared(name)
    path=joinpath(PLAN["prepared_directory"],name)
    entry=only(filter(f->f["path"]==path,TOML.parsefile(joinpath(REPO,PLAN["preparation_manifest"]))["derived_files"]))
    full=joinpath(ROOT,path); filesize(full)==entry["bytes"] && digest(full)==entry["sha256"] || error("Prepared file changed: $path")
    full
end
"""Byte offsets of dollar matches that have a weather match starting within the window."""
function weather_dollar_matches(text,dollar,weather,before,after)
    starts=[m.offset for m in eachmatch(weather,text)]
    [m for m in eachmatch(dollar,text) if any(s->m.offset-before<=s<=m.offset+after,starts)]
end
function main()
    cohort_dir=joinpath(ROOT,PLAN["cohort_directory"]); token_dir=joinpath(ROOT,PLAN["token_directory"])
    (ispath(cohort_dir) || ispath(token_dir) || isfile(joinpath(REPO,PLAN["selection_manifest"]))) && error("Cohort already fixed; do not resample")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    base=render_prompt(contract); variant=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base)
    # Fixed part of each model's input: development-full-v4 used the same protocol and model.
    fixed=Dict{String,Any}()
    for (model,settings) in PLAN["models"]
        m=TOML.parsefile(joinpath(REPO,settings["fixed_part_manifest"]))
        m["status"]=="completed" || error("development-full-v4 is not complete for $model")
        m["contract"]==contract_fingerprint(contract) || error("development-full-v4 used another protocol for $model")
        m["variant_manifest_sha256"]==digest(joinpath(REPO,PLAN["variant_manifest"])) || error("development-full-v4 used another clarification for $model")
        m["model"]["digest"]==settings["digest"] || error("development-full-v4 used another model for $model")
        fixed[model]=Dict("manifest_sha256"=>digest(joinpath(REPO,settings["fixed_part_manifest"])),
            "minimum_native_prompt_tokens"=>minimum(r["usage"]["prompt_tokens"] for r in m["document_results"]))
    end
    candidates=prepared("news-candidates.parquet"); index=prepared("news-index.parquet"); references=prepared("references.jsonl")
    excluded=Set(r["document_id"] for r in jsonlines(joinpath(ROOT,PLAN["excluded_cohort_directory"],"sidecars.jsonl")))
    for r in JSON3.read(read(joinpath(ROOT,PLAN["excluded_cohort_directory"],"long-input-exclusions.json"),String)); push!(excluded,String(r["document_id"])); end
    db=DBInterface.connect(DuckDB.DB); q(s)=DBInterface.execute(db,s); rows(s)=[Dict{String,Any}(String(k)=>v for (k,v) in pairs(r)) for r in Tables.rowtable(q(s))]
    part=sqlquote(PLAN["partition"])
    q("CREATE TEMP TABLE excluded(document_id VARCHAR)")
    isempty(excluded) || q("INSERT INTO excluded VALUES "*join(["("*sqlquote(id)*")" for id in excluded],","))
    q("""CREATE TEMP TABLE pool AS SELECT i.document_id, i.title, i.url, i.url_key, i.dateTime, i.source_shard, i.file_row_number, i.input_sha256, i.body_copy_hash
         FROM read_parquet($(sqlquote(index))) i
         WHERE i.partition=$part AND i.document_id IN (SELECT document_id FROM read_parquet($(sqlquote(candidates))) WHERE partition=$part)
           AND i.document_id NOT IN (SELECT document_id FROM excluded)""")
    pool_size=only(rows("SELECT count(*) n FROM pool"))["n"]
    shards=joinpath(ROOT,PLAN["news_shards"])
    # The dollar pattern is evaluated by DuckDB (RE2) on the model input text; only pool documents are read.
    q("""CREATE TEMP TABLE dollar AS SELECT p.*, CASE WHEN r.title IS NOT NULL AND r.title<>'' THEN r.title || '\n\n' || r.text ELSE r.text END AS input_text
         FROM read_parquet($(sqlquote(joinpath(shards,"*.parquet"))),filename=true,file_row_number=true) r
         JOIN pool p ON regexp_extract(r.filename,'[^/]+\$')=regexp_extract(p.source_shard,'[^/]+\$') AND r.file_row_number=p.file_row_number
         WHERE regexp_matches(CASE WHEN r.title IS NOT NULL AND r.title<>'' THEN r.title || '\n\n' || r.text ELSE r.text END, $(sqlquote(PLAN["dollar_damage_pattern"])))""")
    dollar_docs=rows("SELECT * FROM dollar")
    dollar=Regex(PLAN["dollar_damage_pattern"]); weather=Regex(PLAN["weather_pattern"])
    selected=Dict{String,Any}[]
    for d in dollar_docs
        text=d["input_text"]; bytes2hex(sha256(text))==d["input_sha256"] || error("Source text changed: $(d["document_id"])")
        isnothing(match(dollar,text)) && error("RE2 and PCRE disagree on $(d["document_id"])")
        hits=weather_dollar_matches(text,dollar,weather,PLAN["weather_window_bytes_before"],PLAN["weather_window_bytes_after"])
        isempty(hits) || push!(selected,merge(d,Dict("dollar_matches"=>[String(m.match) for m in hits])))
    end
    # Candidate links and reference magnitude buckets of every candidate episode.
    q("""CREATE TEMP TABLE episode_buckets AS SELECT DISTINCT episode_id, unnest(['deaths_total','injuries_total','damage_property_usd_cents','damage_crops_usd_cents']) AS field,
           unnest([buckets.deaths_total, buckets.injuries_total, buckets.damage_property_usd_cents, buckets.damage_crops_usd_cents]) AS bucket
         FROM read_json_auto($(sqlquote(references))) WHERE partition=$part""")
    q("CREATE TEMP TABLE links AS SELECT * FROM read_parquet($(sqlquote(candidates))) WHERE partition=$part AND document_id IN (SELECT document_id FROM pool)")
    q("CREATE TEMP TABLE doc_buckets AS SELECT DISTINCT l.document_id, b.field, b.bucket FROM links l JOIN episode_buckets b USING(episode_id)")
    ids_sql(ids)=isempty(ids) ? "('')" : "("*join(sqlquote.(ids),",")*")"
    selected_ids=[d["document_id"] for d in selected]
    links=Dict{String,Vector{Any}}(); for r in rows("SELECT * FROM links WHERE document_id IN $(ids_sql(selected_ids)) ORDER BY document_id, episode_id, event_id, hint")
        push!(get!(links,r["document_id"],Any[]),r) end
    buckets=Dict{String,Dict{String,Vector{String}}}(); for r in rows("SELECT * FROM doc_buckets WHERE document_id IN $(ids_sql(selected_ids)) ORDER BY bucket")
        push!(get!(get!(buckets,r["document_id"],Dict(f=>String[] for f in FIELDS)),r["field"],String[]),r["bucket"]) end
    # Input-size bounds and length exclusions.
    budget=policy["planned_context_tokens"]-policy["output_reserve_tokens"]-policy["safety_margin_tokens"]
    for d in selected
        d["text_bytes"]=sizeof(d["input_text"])
        for (model,settings) in PLAN["models"]
            d[settings["token_field"]]=fixed[model]["minimum_native_prompt_tokens"]+PLAN["boundary_margin_tokens"]+d["text_bytes"]
        end
        d["length_eligible"]=all(d[s["token_field"]]<=budget for s in values(PLAN["models"]))
    end
    eligible=sort(filter(d->d["length_eligible"],selected);by=d->bytes2hex(sha256(PLAN["order_salt"]*"\0"*d["document_id"])))
    long=filter(d->!d["length_eligible"],selected)
    for d in eligible   # every request renders and differs from extraction-v2 only in the protocol message
        for s in values(PLAN["models"]); replace_protocol(render_request(contract,d["input_text"];model=s["alias"]),base,variant); end
    end
    # Magnitude audit: documents per field and bucket (a document counts in every bucket its candidate episodes hold).
    groups=Dict("candidate_pool"=>nothing,"dollar_pattern"=>getindex.(dollar_docs,"document_id"),"selected_before_length"=>selected_ids,
        "excluded_long_input"=>getindex.(long,"document_id"),"selected"=>getindex.(eligible,"document_id"))
    funnel=Dict{String,Any}[]
    for (group,ids) in groups
        filter_sql=isnothing(ids) ? "" : "WHERE document_id IN $(ids_sql(ids))"
        counts=Dict((r["field"],r["bucket"])=>r["n"] for r in rows("SELECT field, bucket, count(DISTINCT document_id) n FROM doc_buckets $filter_sql GROUP BY field, bucket"))
        for f in FIELDS, b in BUCKETS; push!(funnel,Dict("group"=>group,"field"=>f,"bucket"=>b,"documents"=>get(counts,(f,b),0))); end
    end
    mkpath(cohort_dir); mkpath(token_dir)
    metadata(d)=Dict("title"=>d["title"],"url"=>d["url"],"url_key"=>d["url_key"],"published_at_source"=>string(d["dateTime"]),"publication_timezone"=>"unspecified",
        "source_shard"=>d["source_shard"],"file_row_number"=>d["file_row_number"],"input_sha256"=>d["input_sha256"],"body_copy_hash"=>d["body_copy_hash"],"partition"=>PLAN["partition"],"document_id"=>d["document_id"])
    open(joinpath(cohort_dir,"inputs.jsonl"),"w") do io
        for d in eligible; println(io,JSON3.write(Dict("document_id"=>d["document_id"],"genre"=>PLAN["genre"],"text"=>d["input_text"]))); end
    end
    open(joinpath(cohort_dir,"sidecars.jsonl"),"w") do io
        for (order,d) in enumerate(eligible)
            l=links[d["document_id"]]
            println(io,JSON3.write(Dict("document_id"=>d["document_id"],"order"=>order,"genre"=>PLAN["genre"],"input_sha256"=>d["input_sha256"],"input_characters"=>length(d["input_text"]),
                "text_bytes"=>d["text_bytes"],"news_metadata"=>metadata(d),"dollar_matches"=>d["dollar_matches"],"buckets"=>buckets[d["document_id"]],
                "episode_ids"=>sort(unique(String[x["episode_id"] for x in l])),"event_ids"=>sort(unique(String[x["event_id"] for x in l])),
                "links"=>[Dict("hint"=>x["hint"],"episode_id"=>x["episode_id"],"event_id"=>x["event_id"],"lag_days"=>x["lag_days"],"lag_bucket"=>x["lag_bucket"],
                    "partition"=>x["partition"],"link_status"=>"date_place_candidate_only") for x in l])))
        end
    end
    open(io->JSON3.pretty(io,[Dict("document_id"=>d["document_id"],"text_bytes"=>d["text_bytes"],"buckets"=>buckets[d["document_id"]],
        (s["token_field"]=>d[s["token_field"]] for s in values(PLAN["models"]))...) for d in long]),joinpath(cohort_dir,"long-input-exclusions.json"),"w")
    open(io->JSON3.pretty(io,funnel),joinpath(cohort_dir,"magnitude-funnel.json"),"w")
    open(joinpath(token_dir,"tokens.jsonl"),"w") do io
        for (order,d) in enumerate(eligible)
            println(io,JSON3.write(Dict("document_id"=>d["document_id"],"order"=>order,"text_bytes"=>d["text_bytes"],(s["token_field"]=>d[s["token_field"]] for s in values(PLAN["models"]))...)))
        end
    end
    artifacts(dir)=[Dict("path"=>relpath(joinpath(dir,n),ROOT),"bytes"=>filesize(joinpath(dir,n)),"sha256"=>digest(joinpath(dir,n))) for n in sort(readdir(dir))]
    created=string(now(UTC))
    cohort=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>created,"config_sha256"=>digest(joinpath(REPO,CONFIG)),"preparer_sha256"=>digest(@__FILE__),
        "counts"=>Dict("candidate_pool"=>pool_size,"dollar_pattern"=>length(dollar_docs),"selected_before_length"=>length(selected),"excluded_long_input"=>length(long),"selected"=>length(eligible),
            "excluded_development_full_v1"=>length(excluded)),
        "pattern_engines"=>Dict("dollar_damage_pattern"=>"DuckDB regexp_matches (RE2) for selection, PCRE (Julia) for match positions","weather_pattern"=>"PCRE (Julia)"),
        "duckdb_version"=>only(rows("SELECT version() v"))["v"],"model_calls"=>0,"reserved_input_files_opened"=>0,
        "selected_documents"=>[Dict("document_id"=>d["document_id"],"order"=>i) for (i,d) in enumerate(eligible)],"artifacts"=>artifacts(cohort_dir))
    open(io->TOML.print(io,cohort;sorted=true),joinpath(REPO,PLAN["selection_manifest"]),"w")
    tokens=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>created,"config_sha256"=>digest(joinpath(REPO,CONFIG)),"preparer_sha256"=>digest(@__FILE__),
        "contract"=>contract_fingerprint(contract),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),"variant_prompt_sha256"=>bytes2hex(sha256(variant)),
        "fixed_part"=>fixed,"boundary_margin_tokens"=>PLAN["boundary_margin_tokens"],"input_budget_tokens"=>budget,"documents"=>length(eligible),
        "maximum_input_token_bounds"=>Dict(m=>maximum(d[s["token_field"]] for d in eligible;init=0) for (m,s) in PLAN["models"]),
        "model_calls"=>0,"tokenizer_library_used"=>false,"artifacts"=>artifacts(token_dir))
    open(io->TOML.print(io,tokens;sorted=true),joinpath(REPO,PLAN["token_manifest"]),"w")
    println("Pool $(pool_size); dollar pattern $(length(dollar_docs)); with weather term nearby $(length(selected)); long-input exclusions $(length(long)); cohort $(length(eligible)). ",
        "Maximum bounds $(tokens["maximum_input_token_bounds"]) of $(budget). No model called.")
end
main()
