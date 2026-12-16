#!/usr/bin/env julia
using Dates, JSON3, JSONSchema, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","SyntheticDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","DiagnosticReviewV2.jl"))
include(joinpath(@__DIR__,"..","src","PromptReview.jl"))
using .ExtractionContract, .SyntheticDiagnostics, .PromptExperiment, .DiagnosticReviewV2, .PromptReview
length(ARGS)==1 || error("Usage: julia --project=. scripts/report_units_experiment.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/units-prompt-experiment-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const SETTINGS=TOML.parsefile(joinpath(REPO,PLAN["review_configuration"]))
const MATERIAL=TOML.parsefile(joinpath(REPO,SETTINGS["prepared_reference_manifest"]))
const FIELDS=("deaths","injuries","damage_direct","loss_indirect")
digest(path)=bytes2hex(open(sha256,path))
function check_artifacts(manifest)
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Artifact changed: $path")
    end
end
function output_at(path)
    isfile(path) || return nothing
    response=try JSON3.read(read(path,String),Dict{String,Any}) catch; return nothing end
    try JSON3.read(only(response["choices"])["message"]["content"],Dict{String,Any}) catch; nothing end
end
supported(output)=!isnothing(output) && isnothing(JSONSchema.validate(CONTRACT.schema,output))
function field_counts(records)
    Dict(field=>Dict("claims"=>count(r->!isnothing(r[field]["evidence"]),records),
        "quantified"=>count(r->!isnothing(r[field][field in ("deaths","injuries") ? "value" : "amount_as_written"]),records),
        "unquantified"=>count(r->r[field]["qualification"]=="unquantified",records),
        "explicit_zeros"=>field in ("deaths","injuries") ? count(r->r[field]["value"]===0,records) : 0) for field in FIELDS)
end
function comparisons(before,after)
    original=compare_fixture(before,after)
    result=Dict{String,Any}()
    for (field,row) in original["fields"]
        result[field]=Dict("same_claim_representations"=>row["values_agree"],"same_evidence_strings"=>row["evidence_strings_agree"],
            "baseline_claims"=>row["expected_claims"],"variant_claims"=>row["model_claims"],
            "baseline_only_representations"=>row["missing_representations"],"variant_only_representations"=>row["additional_representations"])
        if field in ("deaths","injuries")
            values_only(output)=sort([JSON3.write((value=r[field]["value"],upper_value=r[field]["upper_value"],qualification=r[field]["qualification"],causal_scope=r[field]["causal_scope"])) for r in output["records"] if !isnothing(r[field]["evidence"])])
            result[field]["same_count_values_ignoring_place_date"]=values_only(before)==values_only(after)
        end
    end
    result
end
function unit_anchor_review(before,after,old_checks,text)
    records=supported(after) ? after["records"] : Any[]
    result=Dict{String,Any}[]
    for flag in old_checks["semantic_review_flags"]
        flag["kind"]=="nonmonetary_measure_in_monetary_field" || continue
        field=flag["field"]; original=before["records"][flag["record_index"]][field]
        anchors=Dict{String,Any}[]
        for (index,record) in enumerate(records)
            claim=record[field]; evidence=claim["evidence"]
            (isnothing(evidence) || isempty(strip(evidence))) && continue
            overlap=occursin(original["evidence"],evidence) || occursin(evidence,original["evidence"])
            overlap && occursin(evidence,text) || continue
            push!(anchors,Dict("record_index"=>index,"amount_as_written"=>claim["amount_as_written"],"qualification"=>claim["qualification"],
                "evidence"=>evidence,"qualitative_amount_null"=>isnothing(claim["amount_as_written"]) && claim["qualification"]=="unquantified",
                "still_has_unit_flag"=>nonmonetary_amount(claim["amount_as_written"],evidence,SETTINGS)))
        end
        status=any(a->a["qualitative_amount_null"],anchors) ? "overlapping_evidence_retained_as_qualitative_claim" :
            isempty(records) ? "no_records_retained_check_omission" : isempty(anchors) ? "no_overlapping_quote_found_check_coverage" : "overlapping_claim_requires_review"
        push!(result,Dict("field"=>field,"baseline_record_index"=>flag["record_index"],"baseline_amount"=>original["amount_as_written"],
            "baseline_evidence"=>original["evidence"],"status"=>status,"variant_overlapping_claims"=>anchors,
            "interpretation"=>"Quote overlap and output type only. It is not semantic adjudication or a reference accuracy score."))
    end
    result
end
function financial_expression_review(before,after)
    records=supported(after) ? after["records"] : Any[]
    result=Dict{String,Any}[]
    for (index,record) in enumerate(before["records"]), field in ("damage_direct","loss_indirect")
        claim=record[field]; amount=claim["amount_as_written"]; evidence=claim["evidence"]
        (isnothing(amount) || isempty(strip(amount)) || isnothing(evidence)) && continue
        marker=!isnothing(claim["currency_as_written"]) || occursin(r"[$€£¥]|\b(?:dollars?|euros?|pounds?|USD|EUR|GBP)\b"i,evidence)
        marker && !nonmonetary_amount(amount,evidence,SETTINGS) || continue
        candidates=Dict{String,Any}[]
        for (new_index,new_record) in enumerate(records)
            new=new_record[field]; value=new["amount_as_written"]; span=new["evidence"]
            (isnothing(value) || isempty(strip(value)) || isnothing(span) || isempty(strip(span))) && continue
            original_key=monetary_expression_key(claim); replacement_key=monetary_expression_key(new)
            overlap=!isnothing(original_key) && original_key==replacement_key
            same_quote=occursin(evidence,span) || occursin(span,evidence)
            overlap && same_quote || continue
            push!(candidates,Dict("record_index"=>new_index,"amount_as_written"=>value,"currency_as_written"=>new["currency_as_written"],"qualification"=>new["qualification"],
                "currency_and_qualification_unchanged"=>new["currency_as_written"]==claim["currency_as_written"] && new["qualification"]==claim["qualification"]))
        end
        push!(result,Dict("field"=>field,"baseline_record_index"=>index,"baseline_amount"=>amount,"baseline_currency"=>claim["currency_as_written"],
            "baseline_qualification"=>claim["qualification"],"baseline_evidence"=>evidence,"variant_overlapping_candidates"=>candidates,
            "status"=>any(c->c["currency_and_qualification_unchanged"],candidates) ? "overlapping_amount_currency_and_qualification_retained" : "financial_expression_changed_or_missing_requires_review",
            "interpretation"=>"Baseline currency-marked expressions are review candidates, not gold labels. Scope and semantic support are not established by this overlap check."))
    end
    result
end
csv(value)="\""*replace(isnothing(value) ? "" : string(value),"\""=>"\"\"")*"\""
function write_csv(path,columns,rows)
    open(path,"w") do io
        println(io,join(columns,','))
        for row in rows; println(io,join(csv.(get.(Ref(row),columns,"")),',')); end
    end
end
function main()
    run=TOML.parsefile(joinpath(REPO,PLAN["manifest_path"])); check_artifacts(run)
    digest(joinpath(REPO,CONFIG))==run["config_sha256"] || error("Run configuration changed")
    review=TOML.parsefile(joinpath(REPO,PLAN["baseline_review_manifest"])); check_artifacts(review)
    baseline_review_file=only(filter(f->endswith(f["path"],"/case-review.json"),review["artifacts"]))
    baseline_data=JSON3.read(read(joinpath(ROOT,baseline_review_file["path"]),String),Dict{String,Any})
    prior=Dict(row["case_id"]=>row for row in baseline_data["cases"])
    directory=joinpath(ROOT,PLAN["output_directory"],"reviews",Dates.format(now(UTC),"yyyymmddTHHMMSS")); mkpath(directory)
    snapshot=joinpath(directory,"configuration"); mkpath(snapshot)
    for path in [CONFIG,PLAN["review_configuration"],PLAN["variant_manifest"],PLAN["variant_configuration"],SETTINGS["prepared_reference_manifest"],
        "src/DiagnosticReviewV2.jl","src/SyntheticDiagnostics.jl","src/PromptExperiment.jl","src/PromptReview.jl","scripts/report_units_experiment.jl"]
        destination=joinpath(snapshot,path); mkpath(dirname(destination)); cp(joinpath(REPO,path),destination)
    end
    base=render_prompt(CONTRACT)
    variant=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base)
    cases=JSON3.read(read(joinpath(ROOT,run["run_directory"],"fixed-cases.json"),String),Vector{Dict{String,Any}})
    by_case=Dict(c["case_id"]=>c for c in cases)
    trials=JSON3.read(read(joinpath(ROOT,run["run_directory"],"fixed-trials.json"),String),Vector{Dict{String,Any}})
    results=Dict((r["model"],r["case_id"])=>r for r in run["case_results"])
    rows=Dict{String,Any}[]; table=Dict{String,Any}[]
    for trial in trials
        model=trial["model"]; id=trial["case_id"]; case=by_case[id]; previous=prior[id]["models"][model]
        prior[id]["source_text"]==case["text"] || error("Common source text changed")
        before_request_path=joinpath(ROOT,trial["baseline_request_path"])
        before_response_path=joinpath(ROOT,trial["baseline_response_path"])
        digest(before_request_path)==trial["baseline_request_sha256"] && digest(before_response_path)==trial["baseline_response_sha256"] || error("Baseline pair changed")
        before_request=JSON3.read(read(before_request_path,String),Dict{String,Any})
        after_request=JSON3.read(read(joinpath(ROOT,trial["request_path"]),String),Dict{String,Any})
        verify_prompt_change(before_request,after_request,base,variant)
        prefix=joinpath(ROOT,run["run_directory"],"models",model,"cases",id)
        actual_request=joinpath(prefix,"provider-request.json")
        if isfile(actual_request)
            JSON3.read(read(actual_request,String),Dict{String,Any})==after_request || error("Actual request differs from fixed preview")
        end
        before=output_at(before_response_path); after=output_at(joinpath(prefix,"provider-response.json"))
        before==previous["output"] || error("Baseline review output differs from saved model response")
        checks_before=review_checks(CONTRACT,before,case["text"],SETTINGS)
        checks_before==previous["checks_v2"] || error("Review rules differ from the baseline review")
        checks_after=isnothing(after) ? Dict("baseline_issues"=>["No parsed output"],"remaining_baseline_issues"=>["No parsed output"],"additional_literal_support"=>Any[],"semantic_review_flags"=>Any[]) : review_checks(CONTRACT,after,case["text"],SETTINGS)
        records_after=supported(after) ? after["records"] : Any[]
        change=supported(before) && supported(after) ? comparisons(before,after) : Dict{String,Any}()
        anchors=supported(before) ? unit_anchor_review(before,after,checks_before,case["text"]) : Any[]
        financial=supported(before) ? financial_expression_review(before,after) : Any[]
        row=Dict{String,Any}("model"=>model,"case_id"=>id,"document_id"=>case["document_id"],"group"=>case["group"],"genre"=>case["genre"],
            "source_text"=>case["text"],"sidecar"=>prior[id]["sidecar"],"baseline_output"=>before,"variant_output"=>after,
            "baseline_checks"=>checks_before,"variant_checks"=>checks_after,"baseline_fields"=>previous["fields"],"variant_fields"=>field_counts(records_after),
            "variant_record_shape_supported"=>supported(after),"variant_record_count"=>length(records_after),"changes"=>change,"unit_anchor_review"=>anchors,
            "baseline_record_shape_supported"=>supported(before),"baseline_record_count"=>supported(before) ? length(before["records"]) : 0,"financial_expression_review"=>financial,
            "run_result"=>results[(model,id)],"human_adjudication"=>"not_performed","confirmed_reference_comparisons"=>0)
        if haskey(case,"expected_fixture")
            row["baseline_fixture_comparison"]=previous["fixture_comparison"]
            row["variant_fixture_comparison"]=supported(after) ? compare_fixture(case["expected_fixture"],after) : nothing
        end
        push!(rows,row)
        region=case["genre"]=="synthetic_contract_example" ? "not_applicable_synthetic" : MATERIAL["region"]
        row["region"]=region; row["language"]=MATERIAL["language"]
        line=Dict{String,Any}("model"=>model,"case_id"=>id,"group"=>case["group"],"genre"=>case["genre"],
            "region"=>region,"language"=>MATERIAL["language"],
            "status"=>results[(model,id)]["status"],"baseline_records"=>previous["record_count"],"variant_records"=>length(records_after),
            "baseline_issues"=>length(checks_before["baseline_issues"]),"variant_issues"=>length(checks_after["baseline_issues"]),
            "baseline_remaining_issues"=>length(checks_before["remaining_baseline_issues"]),"variant_remaining_issues"=>length(checks_after["remaining_baseline_issues"]),
            "baseline_semantic_flags"=>length(checks_before["semantic_review_flags"]),"variant_semantic_flags"=>length(checks_after["semantic_review_flags"]),
            "fields_with_different_representations"=>join(sort([field for (field,c) in change if !c["same_claim_representations"]]),";"),
            "deaths_values_unchanged_ignoring_place_date"=>isempty(change) ? "unavailable" : change["deaths"]["same_count_values_ignoring_place_date"],
            "injuries_values_unchanged_ignoring_place_date"=>isempty(change) ? "unavailable" : change["injuries"]["same_count_values_ignoring_place_date"],
            "unit_anchor_statuses"=>join([a["status"] for a in anchors],";"))
        line["financial_expression_review_items"]=count(f->f["status"]=="financial_expression_changed_or_missing_requires_review",financial)
        for (arm,diagnostic) in (("baseline",previous["diagnostic"]),("variant",results[(model,id)]))
            usage=get(diagnostic,"usage",Dict{String,Any}())
            line[arm*"_wall_seconds"]=get(diagnostic,"wall_seconds","")
            line[arm*"_input_tokens"]=get(usage,"prompt_tokens","")
            line[arm*"_output_tokens"]=get(usage,"completion_tokens","")
            line[arm*"_cached_input_tokens"]=get(get(usage,"prompt_tokens_details",Dict{String,Any}()),"cached_tokens","")
        end
        push!(table,line)
    end
    observations_path=joinpath(REPO,"config/units-prompt-observations-v1.toml")
    observations=isfile(observations_path) ? TOML.parsefile(observations_path)["observations"] : Any[]
    if isfile(observations_path)
        cp(observations_path,joinpath(snapshot,"units-prompt-observations-v1.toml"))
        for observation in observations
            row=only(filter(r->r["model"]==observation["model"] && r["case_id"]==observation["case_id"],rows))
            occursin(observation["source_evidence"],row["source_text"]) || error("Observation source quote is not exact")
            arm=get(observation,"evidence_arm","variant")
            arm in ("baseline","variant") || error("Unknown observation evidence arm")
            actual=supported(row[arm*"_output"]) ? row[arm*"_output"]["records"] : Any[]
            any(record->any(field->record[field]["evidence"]==observation["model_evidence"],FIELDS),actual) || error("Observation model quote is not in the saved output")
        end
    end
    summaries=Dict{String,Any}[]; funnel=Dict{String,Any}[]
    for (model,group,genre) in unique([(r["model"],r["group"],r["genre"]) for r in rows]), field in FIELDS
        pool=filter(r->r["model"]==model && r["group"]==group && r["genre"]==genre,rows)
        summary=Dict{String,Any}("model"=>model,"group"=>group,"genre"=>genre,"field"=>field,"language"=>MATERIAL["language"],
            "region"=>genre=="synthetic_contract_example" ? "not_applicable_synthetic" : MATERIAL["region"],"documents"=>length(pool),
            "paired_shape_supported_documents"=>count(r->haskey(r["changes"],field),pool),
            "same_claim_representation_documents"=>count(r->haskey(r["changes"],field) && r["changes"][field]["same_claim_representations"],pool),
            "same_count_values_ignoring_place_date_documents"=>field in ("deaths","injuries") ? count(r->haskey(r["changes"],field) && r["changes"][field]["same_count_values_ignoring_place_date"],pool) : 0,
            "confirmed_reference_comparisons"=>0,"is_accuracy_metric"=>false)
        for arm in ("baseline","variant")
            summary[arm*"_malformed_or_missing_output_documents"]=count(r->!r[arm*"_record_shape_supported"],pool)
            summary[arm*"_explicit_empty_output_documents"]=count(r->r[arm*"_record_shape_supported"] && r[arm*"_record_count"]==0,pool)
            summary[arm*"_claims"]=sum(r[arm*"_fields"][field]["claims"] for r in pool)
            summary[arm*"_quantified_claims"]=sum(r[arm*"_fields"][field]["quantified"] for r in pool)
            summary[arm*"_unquantified_claims"]=sum(r[arm*"_fields"][field]["unquantified"] for r in pool)
            summary[arm*"_explicit_zero_claims"]=field in ("deaths","injuries") ? sum(r[arm*"_fields"][field]["explicit_zeros"] for r in pool) : "not_computed_for_monetary_fields"
            summary[arm*"_unit_flag_claims"]=sum(count(f->f["field"]==field && f["kind"]=="nonmonetary_measure_in_monetary_field",r[arm*"_checks"]["semantic_review_flags"]) for r in pool)
            summary[arm*"_semantic_flag_claims"]=sum(count(f->f["field"]==field,r[arm*"_checks"]["semantic_review_flags"]) for r in pool)
            summary[arm*"_target_field_flagged_documents"]=count(r->any(issue->occursin("/"*field,issue),r[arm*"_checks"]["remaining_baseline_issues"]),pool)
            summary[arm*"_context_or_schema_flagged_documents"]=count(r->any(issue->startswith(issue,"schema:") || occursin("/place:",issue) || occursin("/date:",issue),r[arm*"_checks"]["remaining_baseline_issues"]),pool)
        end
        push!(summaries,summary)
        genre=="synthetic_contract_example" && continue
        for axis in ("deaths_total","injuries_total","damage_property_usd_cents","damage_crops_usd_cents"), bucket in ["no_reference_candidate","missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]
            subset=filter(r->begin b=r["sidecar"]["buckets"][axis]; bucket in (isempty(b) ? ["no_reference_candidate"] : b) end,pool)
            entry=Dict{String,Any}("model"=>model,"group"=>group,"genre"=>genre,"field"=>field,"reference_magnitude_axis"=>axis,"bucket"=>bucket,"documents"=>length(subset),
                "region"=>MATERIAL["region"],"language"=>MATERIAL["language"])
            for arm in ("baseline","variant")
                entry[arm*"_claims"]=sum((r[arm*"_fields"][field]["claims"] for r in subset);init=0)
                entry[arm*"_unit_flag_claims"]=sum((count(f->f["field"]==field && f["kind"]=="nonmonetary_measure_in_monetary_field",r[arm*"_checks"]["semantic_review_flags"]) for r in subset);init=0)
            end
            push!(funnel,entry)
        end
    end
    write_csv(joinpath(directory,"prompt-change-cases.csv"),sort(collect(keys(first(table)))),table)
    write_csv(joinpath(directory,"field-summary.csv"),sort(collect(keys(first(summaries)))),summaries)
    write_csv(joinpath(directory,"magnitude-funnel.csv"),sort(collect(keys(first(funnel)))),funnel)
    open(io->JSON3.pretty(io,Dict("cases"=>rows,"field_summaries"=>summaries,"assistant_observations"=>observations,
        "interpretation"=>"Controlled prompt changes on development material. Unit flags, quote-overlap retention and representation differences are diagnostics, not correctness labels. The per-case explicit_zeros counters apply to deaths/injuries only; monetary zeros are not computed in those counters. No human adjudication or confirmed reference accuracy measurement.")),joinpath(directory,"case-review.json"),"w")
    report=Dict("version"=>"units-prompt-experiment-v1-review","created_at_utc"=>string(now(UTC)),"audit_status"=>"passed",
        "experiment_manifest_sha256"=>digest(joinpath(REPO,PLAN["manifest_path"])),"baseline_review_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_review_manifest"])),
        "paired_model_cases"=>length(rows),"only_extraction_protocol_message_changed"=>true,"field_summaries"=>summaries,
        "assistant_observation_count"=>length(observations),
        "original_outputs_or_grades_changed"=>false,"claims_filtered"=>false,"human_adjudication"=>"not_performed","confirmed_reference_comparisons"=>0,"reserved_input_files_opened"=>0,
        "artifacts"=>[Dict("path"=>relpath(joinpath(dir,name),ROOT),"bytes"=>filesize(joinpath(dir,name)),"sha256"=>digest(joinpath(dir,name))) for (dir,_,names) in walkdir(directory) for name in sort(names)])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,"sources/units-prompt-experiment-v1-review.toml"),"w")
    println(JSON3.write(Dict("paired_model_cases"=>length(rows),"report_directory"=>relpath(directory,ROOT),"confirmed_reference_comparisons"=>0)))
end
main()
