#!/usr/bin/env julia
# Count every development-full-v2 request with both model tokenizers before any
# inference: same documents and order as development-full-v1, extraction-v2
# protocol. No model call; the cohort is not re-filtered.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","GemmaTokenizer.jl"))
include(joinpath(@__DIR__,"..","src","QwenTokenizer.jl"))
using .ExtractionContract
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_development_full_v2.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-full-v2.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function main()
    isfile(joinpath(REPO,PLAN["token_manifest"])) && error("Token counts already recorded")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,contract.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
    cohort=TOML.parsefile(joinpath(REPO,PLAN["selection_manifest"]))
    cohort["config_sha256"]==digest(joinpath(REPO,PLAN["compared_run_configuration"])) || error("Selection configuration changed")
    for file in cohort["artifacts"]
        path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Fixed cohort changed")
    end
    inputs=jsonlines(joinpath(ROOT,PLAN["cohort_directory"],"inputs.jsonl"))
    getindex.(inputs,"document_id")==getindex.(cohort["selected_documents"],"document_id") || error("Fixed order changed")
    counters=Dict("gemma"=>GemmaTokenizer.token_counter(ROOT,joinpath(REPO,"sources/gemma4-tokenizer-2026-11-02.toml")),
        "qwen"=>QwenTokenizer.token_counter(ROOT,joinpath(REPO,"sources/qwen3.8-tokenizer-2026-11-02.toml")))
    directory=joinpath(ROOT,PLAN["token_directory"]); ispath(directory) && error("Token directory already exists"); mkpath(directory)
    rows=map(enumerate(inputs)) do (order,input)
        row=Dict{String,Any}("document_id"=>input["document_id"],"order"=>order)
        for (model,count) in counters
            tokens=count(render_request(contract,input["text"];model=PLAN["models"][model]["alias"])["messages"])
            tokens+policy["output_reserve_tokens"]+policy["safety_margin_tokens"]<=policy["planned_context_tokens"] || error("$model input/output budget does not fit for $(input["document_id"])")
            row[PLAN["models"][model]["token_field"]]=tokens
        end
        row
    end
    open(io->foreach(r->println(io,JSON3.write(r)),rows),joinpath(directory,"tokens.jsonl"),"w")
    report=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"contract"=>contract_fingerprint(contract),"preparer_sha256"=>digest(@__FILE__),
        "documents"=>length(rows),"maximum_input_tokens"=>Dict(m=>maximum(r[PLAN["models"][m]["token_field"]] for r in rows) for m in keys(counters)),
        "model_calls"=>0,"reserved_input_files_opened"=>0,
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,n),ROOT),"bytes"=>filesize(joinpath(directory,n)),"sha256"=>digest(joinpath(directory,n))) for n in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["token_manifest"]),"w")
    println("Counted $(length(rows)) documents for both models; maximum inputs $(report["maximum_input_tokens"]). No model called.")
end
main()
