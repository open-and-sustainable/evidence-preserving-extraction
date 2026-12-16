#!/usr/bin/env julia
# Read-only audit of the completed run; writes derived tables, never model calls.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/report_synthetic_baseline.jl DATA_ROOT [RUN_MANIFEST]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(ARGS[1])
const RUN_PATH=joinpath(REPO,length(ARGS)==2 ? ARGS[2] : "sources/gemma-synthetic-v1.toml")
digest(path)=bytes2hex(open(sha256,path))
run=TOML.parsefile(RUN_PATH)
@assert run["status"]=="completed" && isempty(run["errors"]) && run["gpu_inventory_intact"]
contract=verify_frozen_contract("sources/extraction-baseline-v1.toml")
@assert contract_fingerprint(contract)==run["contract"]
@assert !run["long_input_test_run"] && run["corpus_documents_read"]==run["corpus_model_calls"]==0
@assert length(run["case_results"])==length(contract.examples)==15
for file in run["artifacts"]
    path=joinpath(ROOT,file["path"])
    @assert filesize(path)==file["bytes"] && digest(path)==file["sha256"]
end
results_file=only(filter(file->endswith(file["path"],"/case-results.json"),run["artifacts"]))
directory=dirname(joinpath(ROOT,results_file["path"]))
examples=Dict(String(example["id"])=>example for example in contract.examples)
review_directory=joinpath(directory,"diagnostic-review")
mkpath(review_directory)
observations=Dict(
    "count_range"=>"The lower/upper death counts and range qualifier agree. The model selected a shorter supporting verbatim quote.",
    "lower_bound_and_money"=>"The monetary strings omit the dollar symbol while currency_as_written retains it. Magnitudes, scopes and qualifiers are preserved; the fixture expects the symbol inside amount_as_written too. This is a representation mismatch for review.",
    "explicit_zero_damage"=>"The explicit zero expression is preserved. The model uses the verbatim scope property damage; the fixture uses property. This is a scope-span choice for review.",
    "undefined_casualties"=>"Deaths and injuries remain unallocated and the ambiguity kind agrees. The model selected a shorter supporting verbatim quote.")
csv(value)="\""*replace(string(value),'"'=>"\"\"")*"\""
table_path=joinpath(review_directory,"case-table.csv")
review=Dict{String,Any}[]
open(table_path,"w") do io
    println(io,"case_id,group,status,structurally_admissible,fixture_values_agree,evidence_strings_agree,differing_fields,input_tokens,output_tokens,wall_seconds")
    for result in run["case_results"]
        @assert result["attempted"] && result["structurally_admissible"] && all(values(result["runtime_checks"]))
        id=result["case_id"]
        example=examples[id]
        prefix=joinpath(directory,"cases",id)
        request=JSON3.read(read(joinpath(prefix,"request.json"),String),Dict{String,Any})
        sent=JSON3.read(read(joinpath(prefix,"provider-request.json"),String),Dict{String,Any})
        @assert request==sent==render_request(contract,String(example["text"]))
        @assert length(sent["messages"])==2
        response=JSON3.read(read(joinpath(prefix,"provider-response.json"),String),Dict{String,Any})
        output=JSON3.read(only(response["choices"])["message"]["content"],Dict{String,Any})
        @assert isempty(validate_output(contract,output,String(example["text"])))
        @assert result["running_model"]["digest"]==contract.config["model_pins"]["gemma_alias_digest"]
        comparison=result["fixture_comparison"]
        differences=sort([field for (field,details) in comparison["fields"] if !details["values_agree"]])
        group=result["in_prompt"] ? "examples_in_protocol" : "other_synthetic_cases"
        cells=[id,group,result["status"],true,comparison["values_agree"],comparison["evidence_strings_agree"],
                join(differences,";"),result["usage"]["prompt_tokens"],result["usage"]["completion_tokens"],round(result["wall_seconds"];digits=3)]
        println(io,join(csv.(cells),','))
        if result["status"]!="matches_fixture"
            push!(review,Dict("case_id"=>id,"automatic_status"=>result["status"],
                "source_text"=>String(example["text"]),"expected_fixture"=>example["expected"],
                "model_output"=>output,"field_comparison"=>comparison["fields"],
                "assistant_observation"=>get(observations,id,"Inspect the saved field and evidence differences."),
                "human_adjudication"=>"not_performed","automatic_result_changed"=>false))
        end
    end
end
open(io->JSON3.pretty(io,review),joinpath(review_directory,"review-items.json"),"w")
cp(@__FILE__,joinpath(review_directory,"report_synthetic_baseline.jl");force=true)
report=Dict("version"=>"gemma-synthetic-review-v1","created_at_utc"=>string(now(UTC)),
    "source_run_manifest"=>relpath(RUN_PATH,REPO),"source_run_sha256"=>digest(RUN_PATH),
    "audit_passed"=>true,"model_calls_by_this_report"=>0,"source_model_calls"=>run["synthetic_model_calls"],
    "structurally_admissible_cases"=>15,"review_items"=>length(review),"automatic_results_changed"=>false,
    "groups"=>run["groups"],"baseline_id"=>run["baseline_id"],"prompt_version"=>run["prompt_version"],
    "limitation"=>"Synthetic diagnostics only. The three protocol examples are reported separately. Fixture representation/evidence differences are review items, not automatically extraction errors; these results do not measure news accuracy or justify selecting a training/retrieval/ensemble intervention.",
    "artifacts"=>[Dict("path"=>relpath(joinpath(review_directory,name),ROOT),"bytes"=>filesize(joinpath(review_directory,name)),"sha256"=>digest(joinpath(review_directory,name))) for name in sort(readdir(review_directory))])
open(io->TOML.print(io,report;sorted=true),joinpath(REPO,"sources/gemma-synthetic-v1-review.toml"),"w")
println("Audit passed: 15/15 admissible; original requests and traces verified; $(length(review)) unchanged review items.")
println("Case table: $table_path")
