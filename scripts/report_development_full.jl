#!/usr/bin/env julia
# Offline evaluation of the development-full runs: link every claim to NOAA
# (link proposals and ranking named in the evaluation config), compare linked claims, and report link
# resolution by magnitude and repeatability on the pilot documents. No model call.
# Works on partial runs: only documents with a saved model response are used.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ReferenceMatchingV2.jl"))
include(joinpath(@__DIR__,"..","src","ReferenceMatchingV3.jl"))
include(joinpath(@__DIR__,"..","src","LinkRanking.jl"))
include(joinpath(@__DIR__,"..","src","ReferenceComparison.jl"))
include(joinpath(@__DIR__,"..","src","NoaaText.jl"))
include(joinpath(@__DIR__,"..","src","DateReader.jl"))
include(joinpath(@__DIR__,"..","src","MoneyScope.jl"))
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","EvidenceChecks.jl"))
using .ReferenceMatchingV2, .ReferenceMatchingV3, .LinkRanking, .ReferenceComparison, .NoaaText, .DateReader, .MoneyScope, .EvidenceChecks
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/report_development_full.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(ARGS[1])
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/diagnostics/development-full-evaluation-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const RUN=TOML.parsefile(joinpath(REPO,PLAN["run_config"]))
const LINK=TOML.parsefile(joinpath(REPO,PLAN["link_config"]))
const RANK=TOML.parsefile(joinpath(REPO,PLAN["ranking_config"]))
const DATE_RULES=get(LINK,"date_rules","v2")
# Aggregate comparison (development-full-evaluation-v8 on): a claim whose top candidates are several NOAA rows,
# of one episode or of tied episodes, is compared with their sum, reported under its own comparison_scope.
const AGGREGATE=get(PLAN,"aggregate_comparison",false)
const AGGREGATE_SCOPES=("rows_of_one_episode","rows_of_tied_episodes")
# Scope-aware money comparison (development-money-evaluation-v3 on): what each dollar claim covers, from its own
# scope_as_written and place (money_scope_config), compared with the matching part of NOAA, alongside the plain comparison.
const MONEY_SCOPE=haskey(PLAN,"money_scope_config") ? load_money_scope(joinpath(REPO,PLAN["money_scope_config"])) : nothing
const SCOPE_CLASSES=("whole","whole_extent_unknown","part","wider","wider_part","overlapping")
# Evidence gate (development-full-evaluation-v13 on): a compared claim whose numeric quote does not support its value
# (evidence_checks_config) is reported as evidence_failed instead of a comparison outcome (rule 4).
const EVIDENCE=haskey(PLAN,"evidence_checks_config") ? load_evidence_checks(joinpath(REPO,PLAN["evidence_checks_config"])) : nothing
# date_rules v4 (link-proposals-v8) used the Python dateparser library; it is loaded only to reproduce those evaluations.
if DATE_RULES=="v4"
    include(joinpath(@__DIR__,"..","src","DateWindows.jl")); using .DateWindows
end
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function pinned(manifest,key,path)
    entry=only(filter(f->f["path"]==path,TOML.parsefile(joinpath(REPO,manifest))[key]))
    digest(joinpath(ROOT,path))==entry["sha256"] || error("Pinned input changed: $path")
    joinpath(ROOT,path)
end
csv(value)="\""*replace(isnothing(value) ? "" : string(value),"\""=>"\"\"")*"\""
function write_csv(path,columns,rows)
    open(path,"w") do io
        println(io,join(columns,','))
        for row in rows; println(io,join(csv.(get.(Ref(row),columns,"")),',')); end
    end
end
content(path)=try JSON3.read(only(JSON3.read(read(path,String),Dict{String,Any})["choices"])["message"]["content"],Dict{String,Any}) catch; nothing end
"""Sum of several NOAA rows: a count only when every row reports it; money sums the reported values (rows without one add nothing)."""
function aggregate_reference(normalized)
    total(axis)=all(n->n[axis]["status"]=="reported",normalized) ? Dict{String,Any}("value"=>sum(n[axis]["value"] for n in normalized),"status"=>"reported") :
        Dict{String,Any}("value"=>nothing,"status"=>"missing")
    money(axis)=(reported=[n[axis]["value"] for n in normalized if n[axis]["status"]=="reported"];
        isempty(reported) ? Dict{String,Any}("value"=>nothing,"status"=>"missing") : Dict{String,Any}("value"=>sum(reported),"status"=>"reported"))
    Dict("deaths_total"=>total("deaths_total"),"injuries_total"=>total("injuries_total"),
        "damage_property_usd_cents"=>money("damage_property_usd_cents"),"damage_crops_usd_cents"=>money("damage_crops_usd_cents"))
end
const FIELDS=("deaths","injuries","damage_direct")
const AXES=("deaths_total","injuries_total","damage_property_usd_cents","damage_crops_usd_cents")
const BUCKETS=["no_reference_candidate","missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]

function main()
    # Reference frames, exactly as link-proposals-v5 builds them.
    gazetteer=load_gazetteer(pinned(LINK["gazetteer_manifest"],"files",LINK["gazetteer_path"]);state=LINK["gazetteer_state"])
    # Claim places: Census list (v3-v7) or GeoNames (v8). NOAA narratives keep the Census list.
    claim_gazetteer=haskey(LINK,"geonames_manifest") ? load_geonames(pinned(LINK["geonames_manifest"],"files",LINK["geonames_path"]),
        pinned(LINK["geonames_manifest"],"files",LINK["geonames_admin2_path"]);country=LINK["geonames_country"],admin1=LINK["gazetteer_state"],
        classes=Tuple(LINK["geonames_feature_classes"])) : gazetteer
    date_table=DATE_RULES=="v5" ? load_date_table(joinpath(REPO,LINK["date_table"])) : nothing
    date_resolver=DATE_RULES=="v5" ? ((raw,pub)->resolve_date_v5(raw,pub,date_table;unstated_window_days=LINK["unstated_window_days"])) :
        DATE_RULES=="v4" ? ((raw,pub)->resolve_date_v4(raw,pub;languages=LINK["date_languages"],unstated_window_days=LINK["unstated_window_days"])) : nothing
    # Regional names in claim places (link-proposals-v10 on), checked against the state's counties in the Census list.
    regions=haskey(LINK,"region_table") ? load_regions(joinpath(REPO,LINK["region_table"]),union(Base.values(gazetteer)...)) : nothing
    frames=Dict{String,Any}[]; values=Dict{String,Any}()
    for line in eachline(pinned(LINK["prepared_reference_manifest"],"derived_files",LINK["reference_path"]))
        row=JSON3.read(line,Dict{String,Any}); row["partition"]==LINK["partition"] || continue
        frame=reference_frame(row); frame["administrative_code"]=string(row["administrative_code_as_reported"]); push!(frames,frame)
        values[row["event_id"]]=Dict("normalized"=>row["normalized"],"buckets"=>row["buckets"])
    end
    attach_zone_counties!(frames,load_zone_crosswalk(pinned(LINK["zone_crosswalk_manifest"],"files",LINK["zone_crosswalk_path"]);state=LINK["gazetteer_state"]))
    noaa=noaa_details(ROOT,joinpath(REPO,LINK["noaa_manifest"]),Set(parse(Int,f["begin_date"][1:4]) for f in frames),LINK["noaa_state"],Set(f["event_id"] for f in frames))
    attach_narrative_places!(frames,Dict(k=>(v.event,v.episode) for (k,v) in noaa),gazetteer;bare_county_exclusions=LINK["bare_county_exclusions"])
    event_types=Dict(k=>v.type for (k,v) in noaa); narratives=Dict(k=>(v.event,v.episode) for (k,v) in noaa)
    # Fixed cohort.
    cohort=TOML.parsefile(joinpath(REPO,RUN["selection_manifest"]))
    for f in cohort["artifacts"]; digest(joinpath(ROOT,f["path"]))==f["sha256"] || error("Cohort changed"); end
    sidecars=jsonlines(joinpath(ROOT,RUN["cohort_directory"],"sidecars.jsonl"))
    directory=joinpath(ROOT,PLAN["output_directory"],Dates.format(now(UTC),"yyyymmddTHHMMSS")); mkpath(joinpath(directory,"configuration"))
    date_files=DATE_RULES=="v5" ? ["src/DateReader.jl",LINK["date_table"]] : DATE_RULES=="v4" ? ["src/DateWindows.jl"] : String[]
    region_files=haskey(LINK,"region_table") ? [LINK["region_table"]] : String[]
    scope_files=isnothing(MONEY_SCOPE) ? String[] : ["src/MoneyScope.jl",PLAN["money_scope_config"]]
    evidence_files=isnothing(EVIDENCE) ? String[] : ["src/EvidenceChecks.jl",PLAN["evidence_checks_config"]]
    texts=isnothing(EVIDENCE) ? Dict{String,String}() : Dict(String(i["document_id"])=>String(i["text"]) for i in jsonlines(joinpath(ROOT,RUN["cohort_directory"],"inputs.jsonl")))
    for path in [CONFIG,PLAN["link_config"],PLAN["ranking_config"],"src/ReferenceMatchingV3.jl","src/LinkRanking.jl","src/ReferenceComparison.jl","src/NoaaText.jl",date_files...,region_files...,scope_files...,evidence_files...,"scripts/report_development_full.jl"]
        cp(joinpath(REPO,path),joinpath(directory,"configuration",basename(path)))
    end
    claims=Dict{String,Any}[]; documents=Dict{String,Any}[]; run_status=Dict{String,Any}()
    for model in PLAN["models"]
        manifest_path=joinpath(REPO,RUN["models"][model]["manifest_path"])
        base=joinpath(ROOT,RUN["output_directory"],model)
        isdir(base) || continue
        run_dir=joinpath(base,last(sort(readdir(base))))
        run_status[model]=isfile(manifest_path) ? TOML.parsefile(manifest_path)["status"] : "running_or_unrecorded"
        for sidecar in sidecars
            id=sidecar["document_id"]; response=joinpath(run_dir,"documents",id,"provider-response.json")
            isfile(response) || continue
            output=content(response)
            publication=sidecar["news_metadata"]["published_at_source"]; title=sidecar["news_metadata"]["title"]
            records=isnothing(output) || !haskey(output,"records") ? Any[] : output["records"]
            push!(documents,Dict("model"=>model,"document_id"=>id,"parseable"=>!isnothing(output),"records"=>length(records),"buckets"=>sidecar["buckets"]))
            for (index,record) in enumerate(records)
                proposal=propose_episodes_v3(record,frames,claim_gazetteer,publication;post_end_days=LINK["post_end_days"],county_mentions=LINK["county_mentions"],
                    date_rules=get(LINK,"date_rules","v2"),unstated_window_days=get(LINK,"unstated_window_days",7),
                    capitalised_places=get(LINK,"capitalised_places",false),date_resolver,
                    proper_noun_boundaries=get(LINK,"proper_noun_boundaries",false),regions)
                ranking=rank_candidates(proposal,record,title,event_types,RANK;narratives)
                row=Dict{String,Any}("model"=>model,"document_id"=>id,"title"=>title,"published_at_source"=>publication,"record_index"=>index,
                    "place_as_written"=>record["place"]["as_written"],"date_as_written"=>record["date"]["as_written"],"date_status"=>proposal["date_resolution"]["status"],
                    "link_status"=>ranking["status"],"candidates"=>length(proposal["proposals"]),"top_episodes"=>join(ranking["top_episodes"],";"),
                    "document_buckets"=>sidecar["buckets"])
                for f in FIELDS
                    claim=record[f]; row[f*"_claim"]=f=="damage_direct" ? claim["amount_as_written"] : claim["value"]
                    row[f*"_qualification"]=claim["qualification"]; row[f*"_outcome"]="not_linked"
                end
                if !isnothing(MONEY_SCOPE)
                    row["damage_direct_scope_as_written"]=get(record["damage_direct"],"scope_as_written",nothing)
                    row["damage_direct_scoped_outcome"]="not_linked"
                end
                rows_of(e)=only(filter(p->p["episode_id"]==e,proposal["proposals"]))["source_rows"]
                # Several rows are summed only over event types compatible with the claim's hazard.
                compatible_rows(rows)=[r for r in rows if event_types[r["event_id"]] in ranking["compatible_event_types"]]
                tops=filter(c->c["episode_id"] in ranking["top_episodes"],ranking["candidates"])
                scope=nothing; rows=Any[]
                # A unique top candidate within the after-end grace (link-ranking-v6) is compared like an inside one, flagged by link_date_relation.
                if ranking["status"] in ("unique_top_candidate_not_confirmed","unique_top_candidate_within_grace_after_end_not_confirmed")
                    rows=rows_of(only(ranking["top_episodes"]))
                    scope=length(rows)==1 ? "single_row" : "rows_of_one_episode"
                    AGGREGATE && scope=="rows_of_one_episode" && !isempty(ranking["compatible_event_types"]) && (rows=compatible_rows(rows))
                elseif AGGREGATE && ranking["status"]=="tied_top_candidates_not_confirmed" && all(c->c["hazard"]=="compatible" && c["interval"] in ("inside","after_end_within_grace"),tops)
                    rows=compatible_rows([r for e in ranking["top_episodes"] for r in rows_of(e)]); scope="rows_of_tied_episodes"
                end
                if !isnothing(scope) && !isempty(rows)
                    row["link_date_relation"]=join(unique(c["interval"] for c in tops),";")
                    row["claim_days_after_reference_end"]=minimum(c["min_days_after_end"] for c in tops)
                    row["comparison_scope"]=scope; row["reference_episodes"]=join(unique(r["episode_id"] for r in rows),";")
                    row["reference_rows"]=length(rows); row["reference_event_ids"]=join([r["event_id"] for r in rows],";")
                    lag=Dates.value(Date(first(publication,10))-Date(minimum(r["begin_date"] for r in rows)))
                    row["lag_days_from_reference_start"]=lag; row["lag_bucket"]=lag_bucket(lag)
                    if scope=="single_row" || AGGREGATE
                        n=scope=="single_row" ? values[only(rows)["event_id"]]["normalized"] : aggregate_reference([values[r["event_id"]]["normalized"] for r in rows])
                        row["deaths_reference"]=n["deaths_total"]["value"]; row["injuries_reference"]=n["injuries_total"]["value"]
                        row["deaths_outcome"]=compare_count(record["deaths"],n["deaths_total"])
                        row["injuries_outcome"]=compare_count(record["injuries"],n["injuries_total"])
                        outcome,ratio=compare_money(record["damage_direct"],n["damage_property_usd_cents"],n["damage_crops_usd_cents"])
                        row["damage_direct_outcome"]=outcome; row["damage_direct_ratio"]=ratio
                        row["damage_reference_usd_cents"]=sum(x["value"] for x in (n["damage_property_usd_cents"],n["damage_crops_usd_cents"]) if x["status"]=="reported";init=0)
                        if !isnothing(MONEY_SCOPE)
                            money=record["damage_direct"]; cents=parse_usd_cents(money["amount_as_written"],money["currency_as_written"])
                            if isnothing(money["qualification"]); row["damage_direct_scoped_outcome"]="claim_absent"
                            elseif money["qualification"]=="unquantified"; row["damage_direct_scoped_outcome"]="unquantified_claim"
                            elseif isnothing(cents); row["damage_direct_scoped_outcome"]="not_a_single_usd_amount"
                            else
                                # Classified from the claim alone; finished after all claims are read (breakdown components).
                                target,part=asset_scope(row["damage_direct_scope_as_written"],MONEY_SCOPE)
                                level,counties=claim_extent(proposal["census_places"])
                                extent=extent_relation(counties,rows)
                                area=nothing
                                if extent=="wider"
                                    seen=Set{String}(); proposed=Any[]
                                    for p in proposal["proposals"], r in p["source_rows"]
                                        r["event_id"] in seen && continue; push!(seen,r["event_id"]); push!(proposed,r)
                                    end
                                    isempty(ranking["compatible_event_types"]) || (proposed=compatible_rows(proposed))
                                    isempty(proposed) || (area=target_value(aggregate_reference([values[r["event_id"]]["normalized"] for r in proposed]),target))
                                    row["area_reference_rows"]=length(proposed)
                                end
                                row["damage_scope_target"]=target; row["damage_scope_part"]=part; row["place_level"]=level; row["place_extent"]=extent
                                row["_scope"]=Dict("cents"=>cents,"part"=>part,"extent"=>extent,"linked"=>target_value(n,target),"area"=>area)
                            end
                        end
                    else
                        for f in FIELDS; row[f*"_outcome"]="multiple_reference_rows_not_summed"; end
                        isnothing(MONEY_SCOPE) || (row["damage_direct_scoped_outcome"]="multiple_reference_rows_not_summed")
                    end
                end
                if !isnothing(EVIDENCE)
                    for f in FIELDS
                        status=evidence_status(record[f],f,texts[id],EVIDENCE); row[f*"_evidence"]=status
                        status in ("quote_not_in_text","value_not_in_quote") || continue
                        row[f*"_outcome"]=="not_linked" || (row[f*"_outcome"]="evidence_failed")
                        if f=="damage_direct" && !isnothing(MONEY_SCOPE) && row["damage_direct_scoped_outcome"]!="not_linked"
                            delete!(row,"_scope"); row["damage_direct_scoped_outcome"]="evidence_failed"
                        end
                    end
                end
                push!(claims,row)
            end
        end
    end
    # Scope-aware money comparison: breakdown components within one document and one set of reference rows, then class and outcome.
    if !isnothing(MONEY_SCOPE)
        groups=Dict{Tuple{String,String,String},Vector{Dict{String,Any}}}()
        for c in claims; haskey(c,"_scope") && push!(get!(groups,(c["model"],c["document_id"],c["reference_event_ids"]),Dict{String,Any}[]),c); end
        for group in Base.values(groups)
            components=breakdown_components([c["_scope"]["cents"] for c in group];tolerance=MONEY_SCOPE["breakdown_tolerance"],minimum=MONEY_SCOPE["breakdown_minimum_components"])
            for (i,c) in enumerate(group)
                s=pop!(c,"_scope"); component=i in components
                class=comparison_class(s["part"],s["extent"],component)
                reference=class in ("wider","wider_part") ? s["area"] : s["linked"]
                outcome,ratio=scoped_outcome(class,s["cents"],reference)
                c["damage_breakdown_component"]=component; c["damage_comparison_class"]=class
                c["damage_scoped_reference_usd_cents"]=reference; c["damage_scoped_ratio"]=ratio; c["damage_direct_scoped_outcome"]=outcome
            end
        end
    end
    # Field outcomes for linked claims, by comparison scope (single rows and sums are never pooled), overall and by lag bucket.
    summary=Dict{String,Any}[]
    scope_of(c)=get(c,"comparison_scope","not_compared")
    summary_fields=isnothing(MONEY_SCOPE) ? FIELDS : (FIELDS...,"damage_direct_scoped")
    for model in PLAN["models"], f in summary_fields
        pool=filter(c->c["model"]==model,claims)
        for scope in sort(unique(scope_of.(pool))), outcome in sort(unique([c[f*"_outcome"] for c in pool if scope_of(c)==scope]))
            for bucket in ["all","before_event","days_0_1","days_2_7","days_8_30","days_31_plus"]
                n=count(c->scope_of(c)==scope && c[f*"_outcome"]==outcome && (bucket=="all" || get(c,"lag_bucket","")==bucket),pool)
                (n>0 || bucket=="all") && push!(summary,Dict("model"=>model,"field"=>f,"comparison_scope"=>scope,"outcome"=>outcome,"lag_bucket"=>bucket,"claims"=>n))
            end
        end
    end
    single(c)=get(c,"comparison_scope","")=="single_row"
    summed(c)=AGGREGATE && get(c,"comparison_scope","") in AGGREGATE_SCOPES
    # Link resolution by the document's reference magnitude bucket (rule 3).
    resolution=Dict{String,Any}[]
    for model in PLAN["models"], axis in AXES, bucket in BUCKETS
        inb(c)=bucket in (isempty(c["document_buckets"][axis]) ? ["no_reference_candidate"] : c["document_buckets"][axis])
        pool=filter(c->c["model"]==model && inb(c),claims)
        docs=filter(d->d["model"]==model && bucket in (isempty(d["buckets"][axis]) ? ["no_reference_candidate"] : d["buckets"][axis]),documents)
        push!(resolution,Dict("model"=>model,"axis"=>axis,"bucket"=>bucket,"documents"=>length(docs),"documents_with_claims"=>count(d->d["records"]>0,docs),
            "claims"=>length(pool),"claims_with_candidates"=>count(c->c["candidates"]>0,pool),
            "claims_uniquely_linked"=>count(c->c["link_status"]=="unique_top_candidate_not_confirmed",pool),
            "claims_single_row_comparable"=>count(single,pool),"claims_aggregate_comparable"=>count(summed,pool)))
    end
    # Share of compared dollar claims in each scope class by the document's damage magnitude bucket (rule 3: the classing must not act as a size threshold).
    scope_by_magnitude=Dict{String,Any}[]
    if !isnothing(MONEY_SCOPE)
        for model in PLAN["models"], axis in ("damage_property_usd_cents","damage_crops_usd_cents"), bucket in BUCKETS
            pool=filter(c->c["model"]==model && haskey(c,"damage_comparison_class") &&
                bucket in (isempty(c["document_buckets"][axis]) ? ["no_reference_candidate"] : c["document_buckets"][axis]),claims)
            entry=Dict{String,Any}("model"=>model,"axis"=>axis,"bucket"=>bucket,"usd_claims_compared"=>length(pool))
            for class in SCOPE_CLASSES; entry[class]=count(c->c["damage_comparison_class"]==class,pool); end
            push!(scope_by_magnitude,entry)
        end
    end
    # Repeatability: the pilot documents were run before with the same protocol and model.
    repeat=Dict{String,Any}[]
    pilot_paths=Dict{Tuple{String,String},String}()
    for m in PLAN["pilot_manifests"], a in TOML.parsefile(joinpath(REPO,m))["artifacts"]
        hit=match(r"/(?:documents|cases)/(?:[a-z_]+__)?([0-9a-f]{64})/provider-response\.json$",a["path"])
        isnothing(hit) && continue
        pilot_paths[(occursin("qwen",m) ? "qwen" : "gemma",hit[1])]=joinpath(ROOT,a["path"])
    end
    for d in documents
        old=get(pilot_paths,(d["model"],d["document_id"]),nothing); isnothing(old) && continue
        base=joinpath(ROOT,RUN["output_directory"],d["model"]); run_dir=joinpath(base,last(sort(readdir(base))))
        new=content(joinpath(run_dir,"documents",d["document_id"],"provider-response.json"))
        push!(repeat,Dict("model"=>d["model"],"document_id"=>d["document_id"],"identical_output"=>content(old)==new))
    end
    claim_columns=["model","document_id","title","published_at_source","record_index","place_as_written","date_as_written","date_status","link_status","candidates","top_episodes",
        "comparison_scope","link_date_relation","claim_days_after_reference_end","reference_episodes","reference_rows","reference_event_ids","lag_days_from_reference_start","lag_bucket",
        "deaths_claim","deaths_qualification","deaths_reference","deaths_outcome","injuries_claim","injuries_qualification","injuries_reference","injuries_outcome",
        "damage_direct_claim","damage_direct_qualification","damage_reference_usd_cents","damage_direct_ratio","damage_direct_outcome"]
    isnothing(EVIDENCE) || append!(claim_columns,["deaths_evidence","injuries_evidence","damage_direct_evidence"])
    isnothing(MONEY_SCOPE) || append!(claim_columns,["damage_direct_scope_as_written","damage_scope_target","damage_scope_part","damage_breakdown_component",
        "place_level","place_extent","area_reference_rows","damage_comparison_class","damage_scoped_reference_usd_cents","damage_scoped_ratio","damage_direct_scoped_outcome"])
    write_csv(joinpath(directory,"claims.csv"),claim_columns,claims)
    isnothing(MONEY_SCOPE) || write_csv(joinpath(directory,"damage-scope-by-magnitude.csv"),["model","axis","bucket","usd_claims_compared",SCOPE_CLASSES...],scope_by_magnitude)
    write_csv(joinpath(directory,"field-outcomes.csv"),["model","field","comparison_scope","outcome","lag_bucket","claims"],summary)
    write_csv(joinpath(directory,"link-resolution-by-magnitude.csv"),["model","axis","bucket","documents","documents_with_claims","claims","claims_with_candidates","claims_uniquely_linked","claims_single_row_comparable","claims_aggregate_comparable"],resolution)
    write_csv(joinpath(directory,"repeatability.csv"),["model","document_id","identical_output"],repeat)
    overview=Dict(model=>Dict("run_status"=>get(run_status,model,"not_started"),"documents"=>count(d->d["model"]==model,documents),
        "documents_with_claims"=>count(d->d["model"]==model && d["records"]>0,documents),"claims"=>count(c->c["model"]==model,claims),
        "claims_uniquely_linked"=>count(c->c["model"]==model && c["link_status"]=="unique_top_candidate_not_confirmed",claims),
        "claims_uniquely_linked_within_grace"=>count(c->c["model"]==model && c["link_status"]=="unique_top_candidate_within_grace_after_end_not_confirmed",claims),
        "claims_single_row_comparable"=>count(c->c["model"]==model && single(c),claims),
        "claims_aggregate_comparable"=>count(c->c["model"]==model && summed(c),claims),
        "repeat_documents"=>count(r->r["model"]==model,repeat),"repeat_identical"=>count(r->r["model"]==model && r["identical_output"],repeat)) for model in PLAN["models"])
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"config_sha256"=>digest(joinpath(REPO,CONFIG)),"overview"=>overview,
        "model_calls"=>0,"confirmed_by_human"=>0,"date_parser"=>DATE_RULES=="v5" ? "DateReader, $(date_table.version), sha256 $(digest(joinpath(REPO,LINK["date_table"])))" :
            DATE_RULES=="v4" ? "dateparser "*dateparser_version() : "rules_in_ReferenceMatchingV3","interpretation"=>PLAN["interpretation"],
        "artifacts"=>[Dict("path"=>relpath(joinpath(dir,n),ROOT),"bytes"=>filesize(joinpath(dir,n)),"sha256"=>digest(joinpath(dir,n))) for (dir,_,names) in walkdir(directory) for n in sort(names)])
    isnothing(EVIDENCE) || (report["evidence_checks"]="$(EVIDENCE["version"]), sha256 $(digest(joinpath(REPO,PLAN["evidence_checks_config"])))")
    isnothing(MONEY_SCOPE) || (report["money_scope"]="$(MONEY_SCOPE["version"]), sha256 $(digest(joinpath(REPO,PLAN["money_scope_config"])))")
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println(JSON3.write(Dict("overview"=>overview,"report_directory"=>relpath(directory,ROOT))))
end
main()
