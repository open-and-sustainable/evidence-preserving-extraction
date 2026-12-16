#!/usr/bin/env julia
# Fix the development-long-v1 cohort and its input counts before any inference: the 19
# development news documents that development-full-v1 excluded as long inputs, with the
# development-full-v5 protocol. No tokenizer library and no model call. Gemma inputs are
# counted exactly from the recorded length audit plus one constant measured on development-full-v5;
# Qwen inputs are counted exactly by the checked Julia Qwen token counter. Admission follows output-policy-v2.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","OutputPolicyV2.jl"))
include(joinpath(@__DIR__,"..","src","QwenTokenCounter.jl"))
using .ExtractionContract, .PromptExperiment, .OutputPolicyV2, .QwenTokenCounter
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_development_long_v1.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-long-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const BUCKETS=["no_reference_candidate","missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function verified(manifest,key,path)
    file=only(filter(f->f["path"]==path,TOML.parsefile(joinpath(REPO,manifest))[key]))
    full=joinpath(ROOT,path); filesize(full)==file["bytes"] && digest(full)==file["sha256"] || error("Pinned artifact changed: $path")
    full
end
"""Buckets per field, with no candidate episode written as no_reference_candidate (as in development-full-v1)."""
named_buckets(buckets)=Dict(f=>(isempty(b) ? ["no_reference_candidate"] : collect(String,b)) for (f,b) in buckets)
function main()
    cohort_dir=joinpath(ROOT,PLAN["cohort_directory"]); token_dir=joinpath(ROOT,PLAN["token_directory"])
    (ispath(cohort_dir) || ispath(token_dir) || isfile(joinpath(REPO,PLAN["selection_manifest"])) || isfile(joinpath(REPO,PLAN["token_manifest"]))) &&
        error("Cohort already fixed; do not resample")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    output=load_output_policy_v2(joinpath(REPO,PLAN["output_policy"]),policy)
    base=render_prompt(contract); variant=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base)
    context=policy["planned_context_tokens"]
    # The documents: development-full-v1's long-input exclusions, from its verified cohort.
    excluded=TOML.parsefile(joinpath(REPO,PLAN["excluded_selection_manifest"]))
    excluded["config_sha256"]==digest(joinpath(REPO,PLAN["excluded_selection_configuration"])) || error("development-full-v1 selection configuration changed")
    for file in excluded["artifacts"]; verified(PLAN["excluded_selection_manifest"],"artifacts",file["path"]); end
    long=JSON3.read(read(joinpath(ROOT,PLAN["excluded_cohort_directory"],"long-input-exclusions.json"),String),Vector{Dict{String,Any}})
    length(long)==excluded["excluded_long_input_documents"] || error("Exclusion list and cohort manifest disagree")
    ids=Set(String(r["document_id"]) for r in long)
    audit_entry=only(filter(f->endswith(f["path"],"all-development-length-audit.json"),TOML.parsefile(joinpath(REPO,PLAN["length_audit_manifest"]))["artifacts"]))
    audit=Dict(r["document_id"]=>r for r in JSON3.read(read(verified(PLAN["length_audit_manifest"],"artifacts",audit_entry["path"]),String),Vector{Dict{String,Any}}))
    for r in long; audit[r["document_id"]]["input_tokens"]==r["input_tokens"] || error("Audit count differs for $(r["document_id"])"); end
    prepared(name)=verified(PLAN["preparation_manifest"],"derived_files",joinpath(PLAN["prepared_directory"],name))
    texts=Dict(r["document_id"]=>r for r in jsonlines(prepared("development/news-inputs.jsonl")) if r["document_id"] in ids)
    links=filter(l->l["document_id"] in ids,jsonlines(prepared("development/news-candidate-links.jsonl")))
    metadata=Dict(r["document_id"]=>r for r in jsonlines(prepared("selected-news-metadata.jsonl")) if r["partition"]==PLAN["partition"] && r["document_id"] in ids)
    length(texts)==length(metadata)==length(ids) || error("A long document is missing from the prepared files")
    # Counts: Gemma exact (audit plus one constant), Qwen exact (checked Julia counter). No tokenizer library.
    v5=Dict{String,Any}(); counters=Dict{String,Any}()
    for (model,settings) in PLAN["models"]
        m=TOML.parsefile(joinpath(REPO,settings["v5_manifest"]))
        m["status"]=="completed" || error("development-full-v5 is not complete for $model")
        m["contract"]==contract_fingerprint(contract) || error("development-full-v5 used another protocol for $model")
        m["variant_manifest_sha256"]==digest(joinpath(REPO,PLAN["variant_manifest"])) || error("development-full-v5 used another clarification for $model")
        m["model"]["digest"]==settings["digest"] || error("development-full-v5 used another model for $model")
        natives=Dict(r["document_id"]=>r["usage"]["prompt_tokens"] for r in m["document_results"] if haskey(r,"usage"))
        length(natives)==m["documents"] || error("development-full-v5 lacks a native count for $model")
        entry=Dict{String,Any}("manifest_sha256"=>digest(joinpath(REPO,settings["v5_manifest"])),"documents"=>length(natives),
            "minimum_native_prompt_tokens"=>minimum(values(natives)),"count_method"=>settings["count_method"])
        if settings["count_method"]=="exact_from_length_audit"
            deltas=unique(n-audit[id][settings["audit_field"]] for (id,n) in natives)
            length(deltas)==1 || error("$model native minus audit count is not one constant: $deltas")
            entry["native_minus_audit_tokens"]=only(deltas)
        elseif settings["count_method"]=="exact_from_julia_counter"
            check=TOML.parsefile(joinpath(REPO,settings["counter_check_manifest"]))
            check["status"]=="exact_on_every_request" && isempty(check["mismatches"]) || error("The Qwen token counter check did not agree exactly")
            check["counter_module_sha256"]==digest(joinpath(REPO,settings["counter_module"])) || error("Qwen token counter changed after its check")
            check["tokenizer_manifest_sha256"]==digest(joinpath(REPO,settings["tokenizer_manifest"])) || error("Qwen tokenizer manifest changed after the check")
            any(r->r["run_manifest"]==settings["v5_manifest"] && r["run_manifest_sha256"]==entry["manifest_sha256"] && r["exact_agreements"]==length(natives),check["runs"]) ||
                error("The counter check does not cover development-full-v5 for $model")
            entry["counter_check_manifest_sha256"]=digest(joinpath(REPO,settings["counter_check_manifest"]))
            entry["counter_module_sha256"]=check["counter_module_sha256"]; entry["counter_requests_checked"]=check["requests_checked"]
            counters[model]=load_qwen_counter(ROOT,joinpath(REPO,settings["tokenizer_manifest"]))
        else
            error("Unknown count method for $model")
        end
        v5[model]=entry
    end
    rows=map(collect(ids)) do id
        input=texts[id]; text=input["text"]
        Set(keys(input))==Set(["document_id","genre","text"]) || error("Unexpected source metadata")
        bytes2hex(sha256(text))==audit[id]["input_sha256"] || error("Source text changed: $id")
        row=Dict{String,Any}("document_id"=>id,"text_bytes"=>sizeof(text),"admitted"=>Dict{String,Bool}())
        for (model,settings) in PLAN["models"]
            request=replace_protocol(render_request(contract,text;model=settings["alias"]),base,variant)
            request["max_tokens"]==output["base_output_tokens"] || error("First-pass cap differs from output-policy-v2")
            if settings["count_method"]=="exact_from_length_audit"
                row[model*"_expected_native_prompt_tokens"]=audit[id][settings["audit_field"]]+v5[model]["native_minus_audit_tokens"]
                row[settings["token_field"]]=row[model*"_expected_native_prompt_tokens"]
            else
                row[model*"_expected_native_prompt_tokens"]=count_request(counters[model],request["messages"])
                row[settings["token_field"]]=row[model*"_expected_native_prompt_tokens"]
            end
            row["admitted"][model]=admitted(output,policy,context,row[settings["token_field"]])
        end
        row
    end
    sort!(rows;by=r->bytes2hex(sha256(PLAN["order_salt"]*"\0"*r["document_id"])))
    for (order,row) in enumerate(rows); row["order"]=order; end
    # Size neutrality of admission: documents per field and bucket, admitted or not, per model.
    funnel=Dict{String,Any}[]
    for model in sort(collect(keys(PLAN["models"]))), field in sort(collect(keys(first(values(audit))["buckets"]))), bucket in BUCKETS
        pool=filter(r->bucket in named_buckets(audit[r["document_id"]]["buckets"])[field],rows)
        push!(funnel,Dict("model"=>model,"field"=>field,"bucket"=>bucket,"documents"=>length(pool),
            "admitted"=>count(r->r["admitted"][model],pool),"not_admitted"=>count(r->!r["admitted"][model],pool)))
    end
    mkpath(cohort_dir); mkpath(token_dir)
    open(joinpath(cohort_dir,"inputs.jsonl"),"w") do io
        for r in rows; println(io,JSON3.write(texts[r["document_id"]])); end
    end
    open(joinpath(cohort_dir,"sidecars.jsonl"),"w") do io
        for r in rows
            id=r["document_id"]
            println(io,JSON3.write(merge(audit[id],Dict("order"=>r["order"],"text_bytes"=>r["text_bytes"],"buckets"=>named_buckets(audit[id]["buckets"]),
                "news_metadata"=>metadata[id],"links"=>filter(l->l["document_id"]==id,links)))))
        end
    end
    open(io->JSON3.pretty(io,funnel),joinpath(cohort_dir,"admission-funnel.json"),"w")
    cp(joinpath(REPO,CONFIG),joinpath(cohort_dir,"selection-config.toml")); cp(@__FILE__,joinpath(cohort_dir,"prepare_development_long_v1.jl"))
    open(joinpath(token_dir,"tokens.jsonl"),"w") do io
        for r in rows; println(io,JSON3.write(r)); end
    end
    artifacts(dir)=[Dict("path"=>relpath(joinpath(dir,n),ROOT),"bytes"=>filesize(joinpath(dir,n)),"sha256"=>digest(joinpath(dir,n))) for n in sort(readdir(dir))]
    created=string(now(UTC)); budget=context-output["base_output_tokens"]-policy["safety_margin_tokens"]
    admitted_counts=Dict(m=>count(r->r["admitted"][m],rows) for m in keys(PLAN["models"]))
    cohort=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>created,"config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "preparer_sha256"=>digest(@__FILE__),"excluded_selection_manifest_sha256"=>digest(joinpath(REPO,PLAN["excluded_selection_manifest"])),
        "documents"=>length(rows),"admitted_documents"=>admitted_counts,"model_calls"=>0,"reserved_input_files_opened"=>0,
        "selected_documents"=>[Dict("document_id"=>r["document_id"],"order"=>r["order"]) for r in rows],"admission_funnel"=>funnel,"artifacts"=>artifacts(cohort_dir))
    open(io->TOML.print(io,cohort;sorted=true),joinpath(REPO,PLAN["selection_manifest"]),"w")
    tokens=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>created,"config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "preparer_sha256"=>digest(@__FILE__),"contract"=>contract_fingerprint(contract),"variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),
        "variant_prompt_sha256"=>bytes2hex(sha256(variant)),"output_policy_sha256"=>digest(joinpath(REPO,PLAN["output_policy"])),
        "development_full_v5"=>v5,"boundary_margin_tokens"=>PLAN["boundary_margin_tokens"],"served_context_tokens"=>context,"input_budget_tokens"=>budget,
        "documents"=>length(rows),"admitted_documents"=>admitted_counts,
        "maximum_input_token_counts"=>Dict(m=>maximum(r[s["token_field"]] for r in rows) for (m,s) in PLAN["models"]),
        "model_calls"=>0,"tokenizer_library_used"=>false,"artifacts"=>artifacts(token_dir))
    open(io->TOML.print(io,tokens;sorted=true),joinpath(REPO,PLAN["token_manifest"]),"w")
    for r in rows
        println(lpad(r["order"],2)," ",r["document_id"][1:8]," bytes ",lpad(r["text_bytes"],6),
            join(["  $m $(r[s["token_field"]])$(r["admitted"][m] ? "" : " NOT ADMITTED")" for m in sort(collect(keys(PLAN["models"]))) for s in (PLAN["models"][m],)]))
    end
    println("$(length(rows)) documents; admitted $(admitted_counts) of budget $(budget). No model called.")
end
main()
