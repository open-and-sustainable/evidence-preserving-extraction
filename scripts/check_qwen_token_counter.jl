#!/usr/bin/env julia
# Check the Julia Qwen token counter against the native prompt-token counts that Ollama recorded
# for every saved request of the listed Qwen runs. No model call and no tokenizer library.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","QwenTokenCounter.jl"))
using .QwenTokenCounter
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/check_qwen_token_counter.jl DATA_ROOT [CHECK_CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(ARGS[1])
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/diagnostics/qwen-token-counter-check-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
"""(usage, saved request path) of a document result, or nothing when it has no recorded usage."""
function recorded(run,r)
    documents=joinpath(ROOT,run["run_directory"],"documents",r["document_id"])
    haskey(r,"usage") && return r["usage"],joinpath(documents,"request.json")
    haskey(r,"first_pass") && return r["first_pass"]["usage"],joinpath(documents,"first-pass","request.json")
    nothing
end
function main()
    counter=load_qwen_counter(ROOT,joinpath(REPO,PLAN["tokenizer_manifest"]))
    runs=Dict{String,Any}[]; mismatches=Dict{String,Any}[]
    for path in PLAN["run_manifests"]
        run=TOML.parsefile(joinpath(REPO,path)); agree=0; checked=0; largest=0
        for r in run["document_results"]
            found=recorded(run,r); isnothing(found) && continue
            usage,request_path=found
            request=JSON3.read(read(request_path,String),Dict{String,Any})
            n=count_request(counter,request["messages"]); native=usage["prompt_tokens"]; checked+=1; largest=max(largest,native)
            n==native ? (agree+=1) : push!(mismatches,Dict("run_manifest"=>path,"document_id"=>r["document_id"],"counted"=>n,"native"=>native))
        end
        push!(runs,Dict("run_manifest"=>path,"run_manifest_sha256"=>digest(joinpath(REPO,path)),"model_digest"=>run["model"]["digest"],
            "requests_checked"=>checked,"exact_agreements"=>agree,"largest_native_prompt_tokens"=>largest))
    end
    total=sum(r["requests_checked"] for r in runs)
    report=Dict("version"=>PLAN["version"],"status"=>isempty(mismatches) ? "exact_on_every_request" : "disagrees","created_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"checker_sha256"=>digest(@__FILE__),"counter_module_sha256"=>digest(joinpath(REPO,PLAN["counter_module"])),
        "tokenizer_manifest_sha256"=>digest(joinpath(REPO,PLAN["tokenizer_manifest"])),"tokenizer_library_used"=>false,"model_calls"=>0,
        "requests_checked"=>total,"exact_agreements"=>total-length(mismatches),"runs"=>runs,"mismatches"=>mismatches)
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["result_manifest"]),"w")
    println("$(report["exact_agreements"]) of $total requests counted exactly; status $(report["status"]).")
end
main()
