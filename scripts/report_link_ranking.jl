#!/usr/bin/env julia
# Offline ranking of link-proposals-v3 candidates. No model call; no candidate
# removed; no link confirmed.
using Dates, DuckDB, JSON3, SHA, Tables, TOML
include(joinpath(@__DIR__,"..","src","LinkRanking.jl"))
using .LinkRanking
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/report_link_ranking.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(ARGS[1])
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/link-ranking-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
function verified(entry)
    path=joinpath(ROOT,entry["path"])
    digest(path)==entry["sha256"] || error("Pinned input changed: $(entry["path"])")
    path
end
csv(value)="\""*replace(isnothing(value) ? "" : string(value),"\""=>"\"\"")*"\""
function write_csv(path,columns,rows)
    open(path,"w") do io
        println(io,join(columns,','))
        for row in rows; println(io,join(csv.(get.(Ref(row),columns,"")),',')); end
    end
end
const AXES=("deaths_total","injuries_total","damage_property_usd_cents","damage_crops_usd_cents")
const BUCKETS=["missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]

function main()
    links_manifest=TOML.parsefile(joinpath(REPO,PLAN["input_link_manifest"]))
    links_entry=only(filter(a->endswith(a["path"],"/link-proposals.json"),links_manifest["artifacts"]))
    links=JSON3.read(read(verified(links_entry),String),Dict{String,Any})
    review_entry=only(filter(a->a["path"]==PLAN["input_case_review"],TOML.parsefile(joinpath(REPO,PLAN["input_case_review_manifest"]))["artifacts"]))
    review=Dict(c["case_id"]=>c for c in JSON3.read(read(verified(review_entry),String),Dict{String,Any})["cases"])
    noaa=TOML.parsefile(joinpath(REPO,PLAN["noaa_manifest"]))
    candidate_events=Set(r["event_id"] for c in links["cases"] for m in values(c["link_proposals_v3"]) for l in m for p in l["proposals"] for r in p["source_rows"])
    years=Set(parse(Int,r["begin_date"][1:4]) for c in links["cases"] for m in values(c["link_proposals_v3"]) for l in m for p in l["proposals"] for r in p["source_rows"])
    details=[f for f in noaa["files"] if get(f,"table","")=="details" && f["year"] in years]
    paths=[verified(f) for f in details]
    con=DuckDB.connect(DuckDB.DB())
    sqlpaths="["*join(["'"*replace(p,"'"=>"''")*"'" for p in paths],",")*"]"
    result=DuckDB.execute(con,"SELECT EVENT_ID, EVENT_TYPE, EVENT_NARRATIVE, EPISODE_NARRATIVE FROM read_csv($sqlpaths, all_varchar=true, union_by_name=true, strict_mode=false, ignore_errors=false) WHERE STATE='$(PLAN["noaa_state"])'")
    text(x)=ismissing(x) ? nothing : string(x)
    rows=[r for r in Tables.rows(result) if string(r.EVENT_ID) in candidate_events]
    event_types=Dict(string(r.EVENT_ID)=>string(r.EVENT_TYPE) for r in rows)
    # Narratives are passed to ranking only when the configuration declares event names.
    narratives=haskey(PLAN,"event_names") ? Dict(string(r.EVENT_ID)=>(text(r.EVENT_NARRATIVE),text(r.EPISODE_NARRATIVE)) for r in rows) : nothing
    issubset(candidate_events,keys(event_types)) || error("Event types missing for some candidate rows")
    directory=joinpath(ROOT,PLAN["output_directory"],Dates.format(now(UTC),"yyyymmddTHHMMSS")); mkpath(joinpath(directory,"configuration"))
    for path in [CONFIG,"src/LinkRanking.jl","scripts/report_link_ranking.jl"]
        cp(joinpath(REPO,path),joinpath(directory,"configuration",basename(path)))
    end
    claim_rows=Dict{String,Any}[]; ranked_cases=Dict{String,Any}[]; audit_sets=Dict{Tuple{String,String},Vector{Dict{String,Any}}}()
    for case in links["cases"]
        source=review[case["case_id"]]
        per_model=Dict{String,Any}()
        for model in ("gemma","qwen")
            records=source["models"][model]["record_shape_supported"] ? source["models"][model]["output"]["records"] : Any[]
            ranked=Dict{String,Any}[]
            for link in case["link_proposals_v3"][model]
                record=records[link["record_index"]]
                ranking=rank_candidates(link,record,case["title"],event_types,PLAN;narratives)
                push!(ranked,merge(ranking,Dict("record_index"=>link["record_index"])))
                top=Set(ranking["top_episodes"])
                for p in link["proposals"], r in p["source_rows"]
                    push!(get!(audit_sets,(model,"all"),Dict{String,Any}[]),r["reference_values_after_proposal"]["buckets"])
                    p["episode_id"] in top && push!(get!(audit_sets,(model,"top"),Dict{String,Any}[]),r["reference_values_after_proposal"]["buckets"])
                end
                isempty(link["proposals"]) && continue
                push!(claim_rows,Dict("case_id"=>case["case_id"],"title"=>case["title"],"model"=>model,"record_index"=>link["record_index"],
                    "place_as_written"=>record["place"]["as_written"],"date_as_written"=>record["date"]["as_written"],
                    "hazard_terms"=>join(ranking["hazard_terms"],";"),"claim_event_names"=>join(ranking["claim_event_names"],";"),"hazard_source"=>ranking["hazard_source"],"status"=>ranking["status"],
                    "top_episodes"=>join(ranking["top_episodes"],";"),"candidates"=>length(ranking["candidates"]),
                    "ranked_candidates"=>join(["$(c["rank"]):$(c["episode_id"]):$(join(c["event_types"],"/")):$(c["hazard"]):$(c["name_match"] ? "name" : "-"):$(c["interval"]):p$(c["place_specificity"]):+$(c["min_days_after_end"])d" for c in ranking["candidates"]],";")))
            end
            per_model[model]=ranked
        end
        push!(ranked_cases,Dict("case_id"=>case["case_id"],"title"=>case["title"],"rankings"=>per_model,"confirmed_reference_comparisons"=>0))
    end
    audit=Dict{String,Any}[]
    for model in ("gemma","qwen"), axis in AXES, bucket in BUCKETS
        n(set)=count(b->b[axis]==bucket,get(audit_sets,(model,set),Dict{String,Any}[]))
        push!(audit,Dict("model"=>model,"reference_magnitude_axis"=>axis,"bucket"=>bucket,"all_candidate_rows"=>n("all"),"top_ranked_rows"=>n("top")))
    end
    status_counts=[Dict("model"=>m,"status"=>s,"claims"=>count(r->r["model"]==m && r["status"]==s,claim_rows)) for m in ("gemma","qwen") for s in sort(unique(r["status"] for r in claim_rows))]
    write_csv(joinpath(directory,"claim-ranking.csv"),["case_id","title","model","record_index","place_as_written","date_as_written","hazard_terms","hazard_source","claim_event_names","status","top_episodes","candidates","ranked_candidates"],claim_rows)
    write_csv(joinpath(directory,"magnitude-audit.csv"),["model","reference_magnitude_axis","bucket","all_candidate_rows","top_ranked_rows"],audit)
    write_csv(joinpath(directory,"status-counts.csv"),["model","status","claims"],status_counts)
    open(io->JSON3.pretty(io,Dict("cases"=>ranked_cases,"interpretation"=>"Ranking for review only. All candidates retained; no confirmed links.")),joinpath(directory,"link-ranking.json"),"w")
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "input_link_proposals"=>links_entry,"input_case_review"=>review_entry,"noaa_details_files"=>[f["path"] for f in details],
        "claims_with_candidates"=>Dict(m=>count(r->r["model"]==m,claim_rows) for m in ("gemma","qwen")),
        "status_counts"=>status_counts,"candidates_removed"=>0,"model_calls"=>0,"damage_values_used_for_ranking"=>false,
        "confirmed_reference_comparisons"=>0,"human_adjudication"=>"not_performed",
        "artifacts"=>[Dict("path"=>relpath(joinpath(dir,name),ROOT),"bytes"=>filesize(joinpath(dir,name)),"sha256"=>digest(joinpath(dir,name))) for (dir,_,names) in walkdir(directory) for name in sort(names)])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println(JSON3.write(Dict("status_counts"=>status_counts,"report_directory"=>relpath(directory,ROOT))))
end
main()
