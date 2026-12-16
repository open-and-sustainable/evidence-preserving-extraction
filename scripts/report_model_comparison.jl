#!/usr/bin/env julia
using Dates, JSON3, JSONSchema, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","SyntheticDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","DiagnosticReviewV2.jl"))
include(joinpath(@__DIR__,"..","src","ReferenceMatchingV2.jl"))
using .ExtractionContract, .SyntheticDiagnostics, .DiagnosticReviewV2, .ReferenceMatchingV2
length(ARGS)==1 || error("Usage: julia --project=. scripts/report_model_comparison.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostic-review-v2.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function verify_artifacts(manifest)
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Artifact changed: $path")
    end
end
function read_output(path)
    isfile(path) || return nothing
    response=try JSON3.read(read(path,String),Dict{String,Any}) catch; return nothing end
    !haskey(response,"choices") && return nothing
    try JSON3.read(only(response["choices"])["message"]["content"],Dict{String,Any}) catch; nothing end
end
shape_ok(output)=!isnothing(output) && isnothing(JSONSchema.validate(CONTRACT.schema,output))
function model_comparison(left,right)
    comparison=compare_fixture(left,right)
    Dict(field=>Dict("same_representations"=>row["values_agree"],"same_evidence_strings"=>row["evidence_strings_agree"],
        "gemma_claims"=>row["expected_claims"],"qwen_claims"=>row["model_claims"],
        "gemma_only_representations"=>row["missing_representations"],"qwen_only_representations"=>row["additional_representations"])
        for (field,row) in comparison["fields"])
end
csv(value)="\""*replace(isnothing(value) ? "" : string(value),"\""=>"\"\"")*"\""
function write_csv(path,columns,rows)
    open(path,"w") do io
        println(io,join(columns,','))
        for row in rows; println(io,join(csv.(get.(Ref(row),columns,"")),',')); end
    end
end
function main()
    run=TOML.parsefile(joinpath(REPO,PLAN["comparison_manifest"])); verify_artifacts(run)
    directory=joinpath(ROOT,PLAN["output_directory"],Dates.format(now(UTC),"yyyymmddTHHMMSS")); mkpath(directory)
    snapshot=joinpath(directory,"configuration"); mkpath(snapshot)
    for path in [CONFIG,PLAN["baseline_manifest"],"src/DiagnosticReviewV2.jl","src/ReferenceMatchingV2.jl","src/SyntheticDiagnostics.jl","scripts/report_model_comparison.jl"]
        cp(joinpath(REPO,path),joinpath(snapshot,basename(path)))
    end
    cases=JSON3.read(read(joinpath(ROOT,run["run_directory"],"fixed-cases.json"),String),Vector{Dict{String,Any}})
    results=Dict(row["case_id"]=>row for row in run["case_results"])
    preparation=TOML.parsefile(joinpath(REPO,PLAN["prepared_reference_manifest"]))
    pin=only(filter(file->file["path"]==PLAN["reference_path"],preparation["derived_files"]))
    digest(joinpath(ROOT,pin["path"]))==pin["sha256"] || error("Reference population changed")
    frames=Dict{String,Any}[]; reference_values=Dict{String,Any}()
    for line in eachline(joinpath(ROOT,pin["path"]))
        row=JSON3.read(line,Dict{String,Any}); row["partition"]==PLAN["partition"] || continue
        push!(frames,reference_frame(row))
        reference_values[row["event_id"]]=Dict("normalized"=>row["normalized"],"buckets"=>row["buckets"],"source_category"=>row["raw"]["SOURCE"])
    end
    open(joinpath(directory,"reference-frame-index.jsonl"),"w") do io
        for frame in frames; println(io,JSON3.write(frame)); end
    end
    rows=Dict{String,Any}[]; case_table=Dict{String,Any}[]
    for case in cases
        id=case["case_id"]
        digest(joinpath(ROOT,case["gemma_request"]))==case["gemma_request_sha256"] && digest(joinpath(ROOT,case["gemma_response"]))==case["gemma_response_sha256"] || error("Gemma paired artifact changed")
        request=JSON3.read(read(joinpath(ROOT,case["request_path"]),String),Dict{String,Any})
        render_request(CONTRACT,case["text"];model=request["model"])==request || error("Qwen request changed protocol or full text")
        gemma_request=JSON3.read(read(joinpath(ROOT,case["gemma_request"]),String),Dict{String,Any})
        merge(request,Dict("model"=>gemma_request["model"]))==gemma_request || error("Model comparison has a request confound")
        sidecar=haskey(case,"cohort_directory") ? only(filter(x->x["document_id"]==case["document_id"],jsonlines(joinpath(ROOT,case["cohort_directory"],"sidecars.jsonl")))) : nothing
        publication=isnothing(sidecar) || isnothing(sidecar["news_metadata"]) ? nothing : sidecar["news_metadata"]["published_at_source"]
        qwen_path=joinpath(ROOT,run["run_directory"],"cases",id,"provider-response.json")
        actual_request_path=joinpath(dirname(qwen_path),"provider-request.json")
        if isfile(actual_request_path)
            JSON3.read(read(actual_request_path,String),Dict{String,Any})==request || error("Qwen actual request differs from its fixed preview")
        end
        model_rows=Dict{String,Any}()
        for (model,path) in (("gemma",joinpath(ROOT,case["gemma_response"])),("qwen",qwen_path))
            output=read_output(path); supported=shape_ok(output)
            checks=isnothing(output) ? Dict("baseline_issues"=>["No parseable model output"],"remaining_baseline_issues"=>["No parseable model output"],"additional_literal_support"=>Any[],"semantic_review_flags"=>Any[]) : review_checks(CONTRACT,output,case["text"],PLAN)
            records=supported ? output["records"] : Any[]
            fields=Dict(field=>Dict("claims"=>count(r->!isnothing(r[field]["evidence"]),records),
                "quantified"=>count(r->!isnothing(r[field][field in ("deaths","injuries") ? "value" : "amount_as_written"]),records),
                "unquantified"=>count(r->r[field]["qualification"]=="unquantified",records),
                "explicit_zeros"=>field in ("deaths","injuries") ? count(r->r[field]["value"]===0,records) : 0)
                for field in ("deaths","injuries","damage_direct","loss_indirect"))
            links=Dict{String,Any}[]
            if !isnothing(sidecar)
                for (index,record) in enumerate(records)
                    proposal=propose_episodes(record,frames,publication)
                    # Values are attached only after date/place proposal generation.
                    # The matching function receives no damage/count information.
                    for episode in proposal["proposals"], frame in episode["source_rows"]
                        frame["reference_values_after_proposal"]=reference_values[frame["event_id"]]
                        frame["publication_lag_from_reference_start"]=publication_lag_context(publication,frame["begin_date"])
                    end
                    push!(links,merge(proposal,Dict("record_index"=>index)))
                end
            end
            diagnostic_path=joinpath(dirname(path),"diagnostic.json")
            diagnostic=isfile(diagnostic_path) ? JSON3.read(read(diagnostic_path,String),Dict{String,Any}) : Dict{String,Any}()
            model_rows[model]=Dict("output"=>output,"record_shape_supported"=>supported,"checks_v2"=>checks,"fields"=>fields,"link_proposals"=>links,
                "record_count"=>length(records),"diagnostic"=>diagnostic,
                "fixture_comparison"=>haskey(case,"expected_fixture") && supported ? compare_fixture(case["expected_fixture"],output) : nothing)
        end
        comparison=model_rows["gemma"]["record_shape_supported"] && model_rows["qwen"]["record_shape_supported"] ? model_comparison(model_rows["gemma"]["output"],model_rows["qwen"]["output"]) : Dict{String,Any}()
        push!(rows,Dict("case_id"=>id,"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],"source_text"=>case["text"],
            "sidecar"=>sidecar,"models"=>model_rows,"model_comparison"=>comparison,"confirmed_reference_comparisons"=>0,"human_adjudication"=>"not_performed"))
        line=Dict{String,Any}("case_id"=>id,"group"=>case["group"],"genre"=>case["genre"],"qwen_run_status"=>results[id]["status"],
            "title"=>isnothing(sidecar) || isnothing(sidecar["news_metadata"]) ? "" : sidecar["news_metadata"]["title"],
            "fields_with_different_representations"=>join(sort([field for (field,data) in comparison if !data["same_representations"]]),";"))
        for model in ("gemma","qwen")
            result=model_rows[model]; check=result["checks_v2"]
            line[model*"_records"]=result["record_count"]
            line[model*"_baseline_issues"]=length(check["baseline_issues"])
            line[model*"_additional_count_support"]=length(check["additional_literal_support"])
            line[model*"_remaining_baseline_issues"]=length(check["remaining_baseline_issues"])
            line[model*"_semantic_review_flags"]=length(check["semantic_review_flags"])
            line[model*"_wall_seconds"]=get(result["diagnostic"],"wall_seconds",nothing)
            line[model*"_input_tokens"]=get(get(result["diagnostic"],"usage",Dict()),"prompt_tokens",nothing)
            line[model*"_output_tokens"]=get(get(result["diagnostic"],"usage",Dict()),"completion_tokens",nothing)
        end
        push!(case_table,line)
    end
    summaries=Dict{String,Any}[]; sensitivities=Dict{String,Any}[]; funnel=Dict{String,Any}[]
    grouping=unique([(row["group"],row["genre"]) for row in rows])
    for (group,genre) in grouping, field in ("deaths","injuries","damage_direct","loss_indirect")
        pool=filter(row->row["group"]==group && row["genre"]==genre,rows)
        paired=filter(row->haskey(row["model_comparison"],field),pool)
        push!(sensitivities,Dict("group"=>group,"genre"=>genre,"field"=>field,"paired_documents"=>length(paired),
            "documents_with_claim_in_either_model"=>count(row->row["model_comparison"][field]["gemma_claims"]+row["model_comparison"][field]["qwen_claims"]>0,paired),
            "same_representation_documents"=>count(row->row["model_comparison"][field]["same_representations"],paired),
            "different_representation_documents"=>count(row->!row["model_comparison"][field]["same_representations"],paired),"is_accuracy_metric"=>false))
        for model in ("gemma","qwen")
            info=[row["models"][model] for row in pool]
            push!(summaries,Dict("group"=>group,"genre"=>genre,"language"=>"en","reference_region"=>genre=="synthetic_contract_example" ? "not_applicable_synthetic" : "California_reference_cohort",
                "source_relationship"=>genre=="noaa_event_narrative" ? "same_record_compilation" : genre=="news" ? "independence_unverified" : "synthetic",
                "model"=>model,"field"=>field,"documents"=>length(pool),"unparseable_or_malformed_documents"=>count(x->!x["record_shape_supported"],info),
                "explicit_empty_output_documents"=>count(x->x["record_shape_supported"] && x["record_count"]==0,info),
                "claims"=>sum(x["fields"][field]["claims"] for x in info),"quantified_claims"=>sum(x["fields"][field]["quantified"] for x in info),
                "unquantified_claims"=>sum(x["fields"][field]["unquantified"] for x in info),"explicit_zero_claims"=>sum(x["fields"][field]["explicit_zeros"] for x in info),
                "baseline_any_field_flagged_documents"=>count(x->!isempty(x["checks_v2"]["baseline_issues"]),info),
                "remaining_any_field_flagged_documents"=>count(x->!isempty(x["checks_v2"]["remaining_baseline_issues"]),info),
                "baseline_target_field_flagged_documents"=>count(x->any(issue->occursin("/"*field,issue),x["checks_v2"]["baseline_issues"]),info),
                "remaining_target_field_flagged_documents"=>count(x->any(issue->occursin("/"*field,issue),x["checks_v2"]["remaining_baseline_issues"]),info),
                "baseline_context_or_schema_flagged_documents"=>count(x->any(issue->startswith(issue,"schema:") || occursin("/place:",issue) || occursin("/date:",issue),x["checks_v2"]["baseline_issues"]),info),
                "documents_with_additional_literal_support"=>count(x->any(f->f["field"]==field,x["checks_v2"]["additional_literal_support"]),info),
                "documents_with_field_semantic_flags"=>count(x->any(f->f["field"]==field,x["checks_v2"]["semantic_review_flags"]),info),"confirmed_reference_comparisons"=>0))
            genre=="synthetic_contract_example" && continue
            # Every extracted field is audited across all four independent
            # reference magnitude axes; indirect loss has no NOAA numeric target.
            for axis in ("deaths_total","injuries_total","damage_property_usd_cents","damage_crops_usd_cents"), bucket in ["no_reference_candidate","missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]
                subset=filter(row->begin b=row["sidecar"]["buckets"][axis]; bucket in (isempty(b) ? ["no_reference_candidate"] : b) end,pool)
                push!(funnel,Dict("group"=>group,"genre"=>genre,"model"=>model,"extracted_field"=>field,"reference_magnitude_axis"=>axis,"bucket"=>bucket,"documents"=>length(subset),
                    "documents_with_any_baseline_flag"=>count(row->!isempty(row["models"][model]["checks_v2"]["baseline_issues"]),subset),
                    "documents_with_field_semantic_flag"=>count(row->any(f->f["field"]==field,row["models"][model]["checks_v2"]["semantic_review_flags"]),subset),
                    "documents_with_date_place_proposal"=>count(row->any(link->!isempty(link["proposals"]),row["models"][model]["link_proposals"]),subset)))
            end
        end
    end
    case_columns=["case_id","group","genre","title","qwen_run_status","fields_with_different_representations",[model*"_"*key for model in ("gemma","qwen") for key in ("records","baseline_issues","additional_count_support","remaining_baseline_issues","semantic_review_flags","wall_seconds","input_tokens","output_tokens")]...]
    write_csv(joinpath(directory,"same-case-table.csv"),case_columns,case_table)
    write_csv(joinpath(directory,"field-summary.csv"),sort(collect(keys(first(summaries)))),summaries)
    write_csv(joinpath(directory,"model-sensitivity.csv"),sort(collect(keys(first(sensitivities)))),sensitivities)
    open(io->JSON3.pretty(io,Dict("cases"=>rows,"field_summaries"=>summaries,"model_sensitivity"=>sensitivities,"magnitude_funnel"=>funnel,
        "interpretation"=>"Representation disagreement and review flags are diagnostic. Neither model is gold; identical mistakes can agree. Confirmed reference comparisons remain zero; human adjudication not performed.")),joinpath(directory,"case-review.json"),"w")
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"audit_status"=>"passed","model_comparison_manifest_sha256"=>digest(joinpath(REPO,PLAN["comparison_manifest"])),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"reference_source"=>pin,"development_reference_rows"=>length(frames),"case_count"=>length(rows),
        "field_summaries"=>summaries,"model_sensitivity"=>sensitivities,"confirmed_reference_comparisons"=>0,"human_adjudication"=>"not_performed",
        "original_outputs_or_grades_changed"=>false,"claims_filtered"=>false,"reserved_input_files_opened"=>0,
        "reference_proposal_documents"=>Dict(model=>count(row->any(link->!isempty(link["proposals"]),row["models"][model]["link_proposals"]),rows) for model in ("gemma","qwen")),
        "artifacts"=>[Dict("path"=>relpath(joinpath(dir,name),ROOT),"bytes"=>filesize(joinpath(dir,name)),"sha256"=>digest(joinpath(dir,name))) for (dir,_,names) in walkdir(directory) for name in sort(names)])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println(JSON3.write(Dict("cases"=>length(rows),"reference_rows"=>length(frames),"proposal_documents"=>report["reference_proposal_documents"],"confirmed_comparisons"=>0,"report_directory"=>relpath(directory,ROOT))))
end
main()
