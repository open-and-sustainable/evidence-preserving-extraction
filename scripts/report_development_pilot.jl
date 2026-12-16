#!/usr/bin/env julia
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","DevelopmentPilot.jl"))
include(joinpath(@__DIR__,"..","src","ReferenceFrames.jl"))
using .ExtractionContract, .DevelopmentPilot, .ReferenceFrames
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/report_development_pilot.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(first(ARGS))
const PLAN=TOML.parsefile(joinpath(REPO,length(ARGS)==2 ? ARGS[2] : "config/diagnostics/development-pilot-v1.toml"))
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function main()
    run=TOML.parsefile(joinpath(REPO,PLAN["manifest_path"]))
    cohort=TOML.parsefile(joinpath(REPO,PLAN["selection_manifest"]))
    run["cohort_manifest_sha256"]==digest(joinpath(REPO,PLAN["selection_manifest"])) || error("Cohort manifest changed")
    for file in [run["artifacts"];cohort["artifacts"]]
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Artifact changed: $path")
    end
    directory=joinpath(ROOT,run["run_directory"])
    review_directory=joinpath(directory,"diagnostic-review"); mkpath(review_directory)
    inputs=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"inputs.jsonl"))
    sidecars=Dict(row["document_id"]=>row for row in jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"sidecars.jsonl")))
    refs=Dict(row["event_id"]=>row for row in jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"references.jsonl")))
    results=Dict(row["document_id"]=>row for row in run["document_results"])
    rows=Dict{String,Any}[]
    for input in inputs
        id=input["document_id"]; result=results[id]; sidecar=sidecars[id]
        prefix=joinpath(directory,"documents",id)
        request=JSON3.read(read(joinpath(prefix,"request.json"),String),Dict{String,Any})
        request==render_request(CONTRACT,input["text"]) || error("Request differs from frozen protocol and full document")
        output=nothing
        if result["attempted"] && isfile(joinpath(prefix,"provider-response.json")) && result["status"]!="run_failure"
            provider_request=JSON3.read(read(joinpath(prefix,"provider-request.json"),String),Dict{String,Any})
            provider_request==request || error("Saved preview and actual request differ")
            response=JSON3.read(read(joinpath(prefix,"provider-response.json"),String),Dict{String,Any})
            output=try JSON3.read(only(response["choices"])["message"]["content"],Dict{String,Any}) catch; nothing end
        end
        issues=isnothing(output) ? ["No parseable extraction"] : validate_output(CONTRACT,output,input["text"])
        shape_ok=!isnothing(output) && haskey(output,"records") && output["records"] isa Vector && !any(issue->startswith(issue,"schema:"),issues)
        records=shape_ok ? output["records"] : Any[]
        fields=Dict(field=>Dict("records_with_evidence"=>count(r->!isnothing(r[field]["evidence"]),records),
            "silent_records"=>count(r->isnothing(r[field]["evidence"]),records),
            "quantified_claims"=>count(r->!isnothing(get(r[field],field in ("deaths","injuries") ? "value" : "amount_as_written",nothing)),records),
            "unquantified_claims"=>count(r->r[field]["qualification"]=="unquantified",records),
            "explicit_zeros"=>field in ("deaths","injuries") ? count(r->r[field]["value"]===0,records) : 0)
            for field in ("deaths","injuries","damage_direct","loss_indirect"))
        candidate_observations=Dict{String,Any}[]
        for (index,record) in enumerate(records), event_id in sidecar["event_ids"]
            ref=refs[event_id]
            publication=isnothing(sidecar["news_metadata"]) ? nothing : sidecar["news_metadata"]["published_at_source"]
            frame=candidate_frame(record,ref,publication)
            for field in ("deaths","injuries")
                claim=record[field]
                target=ref["normalized"][field*"_"*(claim["causal_scope"] in ("direct","indirect") ? claim["causal_scope"] : "total")]["value"]
                push!(candidate_observations,Dict("record_index"=>index,"field"=>field,"episode_id"=>ref["episode_id"],"event_id"=>event_id,
                    "reference_value"=>target,"extracted_value"=>claim["value"],"extracted_qualification"=>claim["qualification"],
                    "outcome"=>count_comparison(claim,target),"numeric_equality_before_scope_confirmation"=>!isnothing(claim["value"]) && !isnothing(target) && claim["value"]==target,
                    "frame_screen"=>frame,
                    "reason"=>"Candidate/source provenance only: place, date, administrative extent and impact scope are not confirmed by this automatic report."))
            end
            money=record["damage_direct"]
            push!(candidate_observations,Dict("record_index"=>index,"field"=>"damage_direct","episode_id"=>ref["episode_id"],"event_id"=>event_id,
                "extracted_amount_as_written"=>money["amount_as_written"],"extracted_currency_as_written"=>money["currency_as_written"],
                "extracted_scope_as_written"=>money["scope_as_written"],"extracted_qualification"=>money["qualification"],
                "reference_property_nominal_usd_cents"=>ref["normalized"]["damage_property_usd_cents"],
                "reference_crops_nominal_usd_cents"=>ref["normalized"]["damage_crops_usd_cents"],"frame_screen"=>frame,
                "outcome"=>"unresolved_link_or_monetary_basis",
                "reason"=>"No automatic property/crop selection, summing, currency inference or approximate tolerance; verify monetary versus asset units and geographic/asset/valuation scope first."))
            push!(candidate_observations,Dict("record_index"=>index,"field"=>"loss_indirect","episode_id"=>ref["episode_id"],"event_id"=>event_id,
                "outcome"=>"qualitative_only","has_claim_evidence"=>!isnothing(record["loss_indirect"]["evidence"]),
                "reason"=>"NOAA has no numeric indirect-loss target. Text support and completeness require qualitative review."))
        end
        candidate_refs=[refs[event] for event in sidecar["event_ids"]]
        reasons=String[]
        isempty(issues) || push!(reasons,"structural_or_evidence_issue")
        isempty(records) && !isempty(candidate_refs) && push!(reasons,"empty_output_with_reference_candidates_check_text_silence_or_relevance")
        any(r->isnothing(r["place"]["as_written"]),records) && push!(reasons,"missing_place_blocks_claim_link")
        any(r->isnothing(r["date"]["as_written"]),records) && push!(reasons,"missing_date_blocks_claim_link")
        length(sidecar["episode_ids"])>1 && push!(reasons,"multiple_candidate_episodes")
        isempty(records) || push!(reasons,"semantic_evidence_and_reference_scope_need_review")
        push!(rows,Dict("document_id"=>id,"genre"=>input["genre"],"source_text"=>input["text"],"sidecar"=>sidecar,
            "run_result"=>result,"output"=>output,"structural_issues"=>issues,"fields"=>fields,
            "record_shape_supported"=>shape_ok,
            "candidate_references"=>candidate_refs,"candidate_numeric_observations"=>candidate_observations,
            "review_reasons"=>reasons,"confirmed_comparisons"=>0,"human_adjudication"=>"not_performed"))
    end
    groups=Dict{String,Any}[]
    for genre in sort(unique(row["genre"] for row in rows)), field in ("deaths","injuries","damage_direct","loss_indirect")
        selected=filter(row->row["genre"]==genre,rows)
        keys_to_sum=("records_with_evidence","silent_records","quantified_claims","unquantified_claims","explicit_zeros")
        counts=Dict(key=>sum(row["fields"][field][key] for row in selected) for key in keys_to_sum)
        push!(groups,merge(counts,Dict("genre"=>genre,"field"=>field,"documents"=>length(selected),
            "language"=>"en","reference_region"=>"California",
            "source_relationship"=>genre=="noaa_event_narrative" ? "same_record_compilation" : "independence_unverified",
            "explicit_empty_output_documents"=>count(row->row["record_shape_supported"] && isempty(row["output"]["records"]),selected),
            "unparseable_or_malformed_output_documents"=>count(row->!row["record_shape_supported"],selected),
            "documents_with_validation_issues"=>count(row->!isempty(row["structural_issues"]),selected),
            "confirmed_comparisons"=>0,"agreement_estimate_available"=>false)))
    end
    csv(value)="\""*replace(isnothing(value) ? "" : string(value),"\""=>"\"\"")*"\""
    open(joinpath(review_directory,"case-table.csv"),"w") do io
        println(io,"document_id,genre,title,status,records,input_tokens,output_tokens,wall_seconds,candidate_episodes,records_missing_place,records_missing_date,review_reasons")
        for row in rows
            result=row["run_result"]; sidecar=row["sidecar"]; records=row["record_shape_supported"] ? row["output"]["records"] : Any[]
            usage=get(result,"usage",Dict())
            cells=[row["document_id"],row["genre"],isnothing(sidecar["news_metadata"]) ? "" : sidecar["news_metadata"]["title"],result["status"],length(records),get(usage,"prompt_tokens",""),get(usage,"completion_tokens",""),get(result,"wall_seconds",""),join(sidecar["episode_ids"],";"),count(r->isnothing(r["place"]["as_written"]),records),count(r->isnothing(r["date"]["as_written"]),records),join(row["review_reasons"],";")]
            println(io,join(csv.(cells),','))
        end
    end
    open(io->JSON3.pretty(io,Dict("documents"=>rows,"groups"=>groups,
        "comparison_policy"=>PLAN["comparison_policy"],"human_adjudication"=>"not_performed")),joinpath(review_directory,"review-items.json"),"w")
    cp(@__FILE__,joinpath(review_directory,"report_development_pilot.jl");force=true)
    for name in ("DevelopmentPilot.jl","ReferenceFrames.jl")
        cp(joinpath(REPO,"src",name),joinpath(review_directory,name);force=true)
    end
    report=Dict("version"=>"gemma-"*PLAN["version"]*"-review","created_at_utc"=>string(now(UTC)),"audit_status"=>"passed",
        "run_manifest_sha256"=>digest(joinpath(REPO,PLAN["manifest_path"])),"cohort_manifest_sha256"=>digest(joinpath(REPO,PLAN["selection_manifest"])),
        "request_verification"=>"Every request equals the frozen protocol and whole selected source document; reference sidecars excluded.",
        "groups"=>groups,"confirmed_comparisons"=>0,"human_adjudication"=>"not_performed","reserved_input_files_opened"=>0,
        "limitation"=>"Claim/source provenance and numerical coincidence cannot confirm reference links or semantic support. No automatic article accuracy estimate is reported. Use this queue to diagnose disagreements, silence, relevance and scope before scoring.",
        "artifacts"=>[Dict("path"=>relpath(joinpath(review_directory,name),ROOT),"bytes"=>filesize(joinpath(review_directory,name)),"sha256"=>digest(joinpath(review_directory,name))) for name in sort(readdir(review_directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,get(PLAN,"review_manifest_path","sources/gemma-development-pilot-v1-review.toml")),"w")
    println(JSON3.write(groups))
end
main()
