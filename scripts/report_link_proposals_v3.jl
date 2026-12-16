#!/usr/bin/env julia
# Offline relinking: recompute reference link proposals for the outputs already
# reviewed in diagnostic-review-v2, with matcher v3, and report the difference.
# No model call, no change to outputs or checks, no confirmation of any link.
using Dates, DuckDB, JSON3, SHA, Tables, TOML
include(joinpath(@__DIR__,"..","src","ReferenceMatchingV2.jl"))
include(joinpath(@__DIR__,"..","src","ReferenceMatchingV3.jl"))
using .ReferenceMatchingV2, .ReferenceMatchingV3
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/report_link_proposals_v3.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(ARGS[1])
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/link-proposals-v3.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
function pinned(manifest_path,key,path)
    entry=only(filter(f->f["path"]==path,TOML.parsefile(joinpath(REPO,manifest_path))[key]))
    digest(joinpath(ROOT,path))==entry["sha256"] || error("Pinned input changed: $path")
    entry
end
csv(value)="\""*replace(isnothing(value) ? "" : string(value),"\""=>"\"\"")*"\""
function write_csv(path,columns,rows)
    open(path,"w") do io
        println(io,join(columns,','))
        for row in rows; println(io,join(csv.(get.(Ref(row),columns,"")),',')); end
    end
end
episodes(proposal)=sort([p["episode_id"] for p in proposal["proposals"]])
rows_of(proposal)=[(p["episode_id"],r["event_id"]) for p in proposal["proposals"] for r in p["source_rows"]]
count_bucket(n)=n==0 ? "0" : n==1 ? "1" : n==2 ? "2" : n<=5 ? "3-5" : "6+"
const AXES=("deaths_total","injuries_total","damage_property_usd_cents","damage_crops_usd_cents")
const BUCKETS=["missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]

function main()
    review_pin=pinned(PLAN["input_review_manifest"],"artifacts",PLAN["input_case_review"])
    reference_pin=pinned(PLAN["prepared_reference_manifest"],"derived_files",PLAN["reference_path"])
    gazetteer_pin=pinned(PLAN["gazetteer_manifest"],"files",PLAN["gazetteer_path"])
    gazetteer=load_gazetteer(joinpath(ROOT,PLAN["gazetteer_path"]);state=PLAN["gazetteer_state"])
    frames=Dict{String,Any}[]; values=Dict{String,Any}()
    for line in eachline(joinpath(ROOT,PLAN["reference_path"]))
        row=JSON3.read(line,Dict{String,Any}); row["partition"]==PLAN["partition"] || continue
        frame=reference_frame(row); frame["administrative_code"]=string(row["administrative_code_as_reported"]); push!(frames,frame)
        values[row["event_id"]]=Dict("normalized"=>row["normalized"],"buckets"=>row["buckets"],"source_category"=>row["raw"]["SOURCE"])
    end
    zone_pin=nothing; zone_coverage=Dict{String,Int}()
    if haskey(PLAN,"zone_crosswalk_path")
        zone_pin=pinned(PLAN["zone_crosswalk_manifest"],"files",PLAN["zone_crosswalk_path"])
        zone_coverage=attach_zone_counties!(frames,load_zone_crosswalk(joinpath(ROOT,PLAN["zone_crosswalk_path"]);state=PLAN["gazetteer_state"]))
    end
    narrative_coverage=Dict{String,Int}()
    if get(PLAN,"narrative_places",false)
        noaa=TOML.parsefile(joinpath(REPO,PLAN["noaa_manifest"]))
        zone_events=Set(f["event_id"] for f in frames if f["administrative_type"]=="Z")
        years=Set(parse(Int,f["begin_date"][1:4]) for f in frames if f["administrative_type"]=="Z")
        paths=[joinpath(ROOT,f["path"]) for f in noaa["files"] if get(f,"table","")=="details" && f["year"] in years]
        for f in noaa["files"]; get(f,"table","")=="details" && f["year"] in years && digest(joinpath(ROOT,f["path"]))!=f["sha256"] && error("NOAA file changed: $(f["path"])"); end
        con=DuckDB.connect(DuckDB.DB())
        list="["*join(["'"*replace(p,"'"=>"''")*"'" for p in paths],",")*"]"
        result=DuckDB.execute(con,"SELECT EVENT_ID, EVENT_NARRATIVE, EPISODE_NARRATIVE FROM read_csv($list, all_varchar=true, union_by_name=true, strict_mode=false, ignore_errors=false) WHERE STATE='$(PLAN["noaa_state"])'")
        text(x)=ismissing(x) ? nothing : string(x)
        narratives=Dict(string(r.EVENT_ID)=>(text(r.EVENT_NARRATIVE),text(r.EPISODE_NARRATIVE)) for r in Tables.rows(result) if string(r.EVENT_ID) in zone_events)
        narrative_coverage=attach_narrative_places!(frames,narratives,gazetteer;bare_county_exclusions=PLAN["bare_county_exclusions"])
    end
    county_mentions=get(PLAN,"county_mentions",false)
    review=JSON3.read(read(joinpath(ROOT,PLAN["input_case_review"]),String),Dict{String,Any})
    directory=joinpath(ROOT,PLAN["output_directory"],Dates.format(now(UTC),"yyyymmddTHHMMSS")); mkpath(joinpath(directory,"configuration"))
    for path in [CONFIG,"src/ReferenceMatchingV2.jl","src/ReferenceMatchingV3.jl","scripts/report_link_proposals_v3.jl"]
        cp(joinpath(REPO,path),joinpath(directory,"configuration",basename(path)))
    end
    cases=Dict{String,Any}[]; diff_rows=Dict{String,Any}[]; claim_rows=Dict{String,Set{Tuple{String,Int,String}}}()
    candidate_counts=Dict{Tuple{String,String,String,String},Int}()
    for case in review["cases"]
        sidecar=case["sidecar"]; isnothing(sidecar) && continue
        metadata=sidecar["news_metadata"]; publication=isnothing(metadata) ? nothing : metadata["published_at_source"]
        title=isnothing(metadata) ? "" : metadata["title"]
        per_model=Dict{String,Any}()
        for model in ("gemma","qwen")
            result=case["models"][model]
            records=result["record_shape_supported"] ? result["output"]["records"] : Any[]
            stored=result["link_proposals"]; length(stored)==length(records) || error("Stored v2 proposals do not cover every record")
            links=Dict{String,Any}[]
            for (index,record) in enumerate(records)
                v2=propose_episodes(record,frames,publication)
                episodes(v2)==episodes(stored[index]) || error("v2 recomputation differs for $(case["case_id"]) $model $index")
                v3=propose_episodes_v3(record,frames,gazetteer,publication;post_end_days=PLAN["post_end_days"],county_mentions)
                # Values are attached only after both proposal sets exist.
                for p in v3["proposals"], r in p["source_rows"]
                    r["reference_values_after_proposal"]=values[r["event_id"]]
                    r["publication_lag_from_reference_start"]=publication_lag_context(publication,r["begin_date"])
                end
                for (version,proposal) in (("v2",v2),("v3",v3)), (_,event) in rows_of(proposal)
                    push!(get!(claim_rows,model*"|"*version,Set{Tuple{String,Int,String}}()),(case["case_id"],index,event))
                end
                for (version,proposal) in (("v2",v2),("v3",v3))
                    key=(model,case["genre"],version,count_bucket(length(proposal["proposals"])))
                    candidate_counts[key]=get(candidate_counts,key,0)+1
                end
                gained=setdiff(episodes(v3),episodes(v2)); lost=setdiff(episodes(v2),episodes(v3))
                relations=join(["$(r["episode_id"]):$(r["place_relation"]):$(r["date_relation"])" for p in v3["proposals"] for r in p["source_rows"]],";")
                push!(diff_rows,Dict("case_id"=>case["case_id"],"genre"=>case["genre"],"group"=>case["group"],"title"=>title,"model"=>model,"record_index"=>index,
                    "place_as_written"=>record["place"]["as_written"],"date_as_written"=>record["date"]["as_written"],
                    "date_status"=>v3["date_resolution"]["status"],"resolved_dates"=>join(v3["date_resolution"]["dates"],";"),
                    "census_places"=>join(["$(p["place_name"])=>$(join(p["counties"],"/"))$(p["relative"] ? " (relative)" : "")" for p in v3["census_places"]],";"),
                    "v2_status"=>v2["status"],"v2_episodes"=>join(episodes(v2),";"),"v3_status"=>v3["status"],"v3_episodes"=>join(episodes(v3),";"),
                    "gained_episodes"=>join(gained,";"),"lost_episodes"=>join(lost,";"),"v3_row_relations"=>relations))
                push!(links,merge(v3,Dict("record_index"=>index,"v2_episodes"=>episodes(v2))))
            end
            per_model[model]=links
        end
        push!(cases,Dict("case_id"=>case["case_id"],"document_id"=>case["document_id"],"genre"=>case["genre"],"group"=>case["group"],"title"=>title,
            "published_at_source"=>publication,"link_proposals_v3"=>per_model,"confirmed_reference_comparisons"=>0,"human_adjudication"=>"not_performed"))
    end
    magnitude=Dict{String,Any}[]
    for model in ("gemma","qwen"), axis in AXES, bucket in BUCKETS
        in_bucket(set)=count(x->values[x[3]]["buckets"][axis]==bucket,set)
        v2=get(claim_rows,model*"|v2",Set{Tuple{String,Int,String}}()); v3=get(claim_rows,model*"|v3",Set{Tuple{String,Int,String}}())
        push!(magnitude,Dict("model"=>model,"reference_magnitude_axis"=>axis,"bucket"=>bucket,"v2_claim_row_proposals"=>in_bucket(v2),
            "v3_claim_row_proposals"=>in_bucket(v3),"gained"=>in_bucket(setdiff(v3,v2)),"lost"=>in_bucket(setdiff(v2,v3))))
    end
    counts=[Dict("model"=>k[1],"genre"=>k[2],"version"=>k[3],"candidate_episodes_per_claim"=>k[4],"claims"=>v) for (k,v) in sort(collect(candidate_counts))]
    diff_columns=["case_id","genre","group","title","model","record_index","place_as_written","date_as_written","date_status","resolved_dates","census_places",
        "v2_status","v2_episodes","v3_status","v3_episodes","gained_episodes","lost_episodes","v3_row_relations"]
    write_csv(joinpath(directory,"record-diff.csv"),diff_columns,diff_rows)
    write_csv(joinpath(directory,"magnitude-audit.csv"),["model","reference_magnitude_axis","bucket","v2_claim_row_proposals","v3_claim_row_proposals","gained","lost"],magnitude)
    write_csv(joinpath(directory,"candidate-counts.csv"),["model","genre","version","candidate_episodes_per_claim","claims"],counts)
    open(io->JSON3.pretty(io,Dict("cases"=>cases,"interpretation"=>"Link proposals only. No proposal is a confirmed comparison; human review has not been performed.")),joinpath(directory,"link-proposals.json"),"w")
    documents(model,version)=count(c->any(l->!isempty(version=="v3" ? l["proposals"] : l["v2_episodes"]),c["link_proposals_v3"][model]),cases)
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "input_case_review"=>review_pin,"reference_source"=>reference_pin,"gazetteer"=>gazetteer_pin,
        "zone_crosswalk"=>something(zone_pin,"not_used"),"development_zone_rows_by_crosswalk_outcome"=>zone_coverage,
        "development_zone_rows_by_narrative_place_source"=>narrative_coverage,"development_reference_rows"=>length(frames),
        "cases_with_reference_sidecar"=>length(cases),"claims"=>length(diff_rows),"model_calls"=>0,"outputs_changed"=>false,"damage_values_used_for_linking"=>false,
        "confirmed_reference_comparisons"=>0,"human_adjudication"=>"not_performed","reserved_input_files_opened"=>0,
        "claims_with_proposal"=>Dict(model=>Dict(v=>count(r->r["model"]==model && !isempty(r[v*"_episodes"]),diff_rows) for v in ("v2","v3")) for model in ("gemma","qwen")),
        "documents_with_proposal"=>Dict(model=>Dict(v=>documents(model,v) for v in ("v2","v3")) for model in ("gemma","qwen")),
        "artifacts"=>[Dict("path"=>relpath(joinpath(dir,name),ROOT),"bytes"=>filesize(joinpath(dir,name)),"sha256"=>digest(joinpath(dir,name))) for (dir,_,names) in walkdir(directory) for name in sort(names)])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println(JSON3.write(Dict("claims"=>report["claims"],"claims_with_proposal"=>report["claims_with_proposal"],
        "documents_with_proposal"=>report["documents_with_proposal"],"report_directory"=>relpath(directory,ROOT))))
end
main()
