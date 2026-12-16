#!/usr/bin/env julia
# Fix the input-size bound of every development-full-v5 request before any inference:
# same documents and order as development-full-v1/v2, extraction-v2 protocol plus the
# damage-field clarification v4 and the evidence clarification (v5). No tokenizer library and no model call: each bound is
# the native prompt-token count development-full-v2 recorded for the same document and
# model plus the UTF-8 byte length of the added protocol text (a token covers at least
# one byte). The runner then requires one constant difference from those counts.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
using .ExtractionContract, .PromptExperiment
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_development_full_v5.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-full-v5.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function main()
    isfile(joinpath(REPO,PLAN["token_manifest"])) && error("Token bounds already recorded")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,contract.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
    base=render_prompt(contract)
    variant=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base)
    added_bytes=sizeof(variant)-sizeof(base); added_bytes>0 || error("The variant adds no text")
    cohort=TOML.parsefile(joinpath(REPO,PLAN["selection_manifest"]))
    cohort["config_sha256"]==digest(joinpath(REPO,PLAN["selection_configuration"])) || error("Selection configuration changed")
    for file in cohort["artifacts"]
        path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Fixed cohort changed")
    end
    inputs=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"inputs.jsonl"))
    getindex.(inputs,"document_id")==getindex.(cohort["selected_documents"],"document_id") || error("Fixed order changed")
    # Every request renders, and differs from the extraction-v2 request only in the protocol message.
    for input in inputs, settings in values(PLAN["models"])
        replace_protocol(render_request(contract,input["text"];model=settings["alias"]),base,variant)
    end
    native=Dict{String,Dict{String,Int}}()
    for (model,settings) in PLAN["models"]
        compared=TOML.parsefile(joinpath(REPO,settings["compared_manifest"]))
        compared["status"]=="completed" || error("development-full-v2 is not complete for $model")
        compared["contract"]==contract_fingerprint(contract) || error("development-full-v2 used another protocol for $model")
        compared["model"]["digest"]==settings["digest"] || error("development-full-v2 used another model for $model")
        native[model]=Dict(r["document_id"]=>r["usage"]["prompt_tokens"] for r in compared["document_results"])
        all(i->haskey(native[model],i["document_id"]),inputs) || error("development-full-v2 lacks token counts for $model")
    end
    directory=joinpath(ROOT,PLAN["token_directory"]); ispath(directory) && error("Token directory already exists"); mkpath(directory)
    rows=map(enumerate(inputs)) do (order,input)
        row=Dict{String,Any}("document_id"=>input["document_id"],"order"=>order)
        for (model,settings) in PLAN["models"]
            v2=native[model][input["document_id"]]; bound=v2+added_bytes
            bound+policy["output_reserve_tokens"]+policy["safety_margin_tokens"]<=policy["planned_context_tokens"] || error("$model input/output budget does not fit for $(input["document_id"])")
            row[model*"_v2_native_prompt_tokens"]=v2; row[settings["token_field"]]=bound
        end
        row
    end
    open(io->foreach(r->println(io,JSON3.write(r)),rows),joinpath(directory,"tokens.jsonl"),"w")
    report=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"contract"=>contract_fingerprint(contract),"preparer_sha256"=>digest(@__FILE__),
        "variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),"variant_prompt_sha256"=>bytes2hex(sha256(variant)),
        "compared_manifest_sha256"=>Dict(m=>digest(joinpath(REPO,s["compared_manifest"])) for (m,s) in PLAN["models"]),
        "added_protocol_bytes"=>added_bytes,"documents"=>length(rows),
        "maximum_input_token_bounds"=>Dict(m=>maximum(r[s["token_field"]] for r in rows) for (m,s) in PLAN["models"]),
        "model_calls"=>0,"reserved_input_files_opened"=>0,"tokenizer_library_used"=>false,
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,n),ROOT),"bytes"=>filesize(joinpath(directory,n)),"sha256"=>digest(joinpath(directory,n))) for n in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["token_manifest"]),"w")
    println("Bounded $(length(rows)) documents for both models; added protocol $(added_bytes) bytes; maximum input bounds $(report["maximum_input_token_bounds"]). No model called.")
end
main()
