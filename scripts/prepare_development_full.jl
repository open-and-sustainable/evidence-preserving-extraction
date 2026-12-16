#!/usr/bin/env julia
# Fix the full development news cohort before any inference. No model call.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","QwenTokenizer.jl"))
using .ExtractionContract, .QwenTokenizer
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_development_full.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-full-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
const POLICY=CONTRACT.config["request_policy"]
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function verified(manifest,key,path)
    file=only(filter(f->f["path"]==path,TOML.parsefile(joinpath(REPO,manifest))[key]))
    full=joinpath(ROOT,path); filesize(full)==file["bytes"] && digest(full)==file["sha256"] || error("Pinned artifact changed: $path")
    full
end
function main()
    directory=joinpath(ROOT,PLAN["cohort_directory"])
    ispath(directory) && error("Cohort already fixed; do not resample")
    prepared(name)=verified(PLAN["preparation_manifest"],"derived_files",joinpath(PLAN["prepared_directory"],name))
    audit_entry=only(filter(f->endswith(f["path"],"all-development-length-audit.json"),TOML.parsefile(joinpath(REPO,PLAN["length_audit_manifest"]))["artifacts"]))
    audit=filter(r->r["genre"]==PLAN["genre"],JSON3.read(read(verified(PLAN["length_audit_manifest"],"artifacts",audit_entry["path"]),String),Vector{Dict{String,Any}}))
    inputs=Dict(r["document_id"]=>r for r in jsonlines(prepared("development/news-inputs.jsonl")))
    links=jsonlines(prepared("development/news-candidate-links.jsonl"))
    metadata=Dict(r["document_id"]=>r for r in jsonlines(prepared("selected-news-metadata.jsonl")) if r["partition"]==PLAN["partition"])
    length(audit)==length(inputs) || error("Length audit does not cover every development news input")
    for row in audit; row["stage_eligible"]=row["input_tokens"]<=PLAN["maximum_input_tokens"]; end
    eligible=sort(filter(r->r["stage_eligible"],audit);by=r->bytes2hex(sha256(PLAN["order_salt"]*"\0"*r["document_id"])))
    count_qwen=token_counter(ROOT,joinpath(REPO,PLAN["qwen_tokenizer_manifest"]))
    mkpath(directory)
    open(joinpath(directory,"inputs.jsonl"),"w") do inputs_io
        open(joinpath(directory,"sidecars.jsonl"),"w") do sidecars_io
            for (order,row) in enumerate(eligible)
                input=inputs[row["document_id"]]
                bytes2hex(sha256(input["text"]))==row["input_sha256"] || error("Source text changed")
                Set(keys(input))==Set(["document_id","genre","text"]) || error("Unexpected source metadata")
                qwen=count_qwen(render_request(CONTRACT,input["text"];model=PLAN["models"]["qwen"]["alias"])["messages"])
                qwen+POLICY["output_reserve_tokens"]+POLICY["safety_margin_tokens"]<=POLICY["planned_context_tokens"] || error("Qwen input/output budget does not fit")
                println(inputs_io,JSON3.write(input))
                println(sidecars_io,JSON3.write(merge(row,Dict("order"=>order,"qwen_input_tokens"=>qwen,
                    "news_metadata"=>metadata[row["document_id"]],"links"=>filter(l->l["document_id"]==row["document_id"],links)))))
            end
        end
    end
    funnel=Dict{String,Any}[]
    for field in sort(collect(keys(first(audit)["buckets"]))), bucket in ["no_reference_candidate","missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]
        pool=filter(r->bucket in (isempty(r["buckets"][field]) ? ["no_reference_candidate"] : r["buckets"][field]),audit)
        push!(funnel,Dict("field"=>field,"bucket"=>bucket,"prepared_documents"=>length(pool),
            "stage_eligible"=>count(r->r["stage_eligible"],pool),"excluded_long_input"=>count(r->!r["stage_eligible"],pool)))
    end
    long=[Dict("document_id"=>r["document_id"],"input_tokens"=>r["input_tokens"]) for r in sort(filter(r->!r["stage_eligible"],audit);by=r->r["input_tokens"])]
    open(io->JSON3.pretty(io,funnel),joinpath(directory,"magnitude-funnel.json"),"w")
    open(io->JSON3.pretty(io,long),joinpath(directory,"long-input-exclusions.json"),"w")
    cp(joinpath(REPO,CONFIG),joinpath(directory,"selection-config.toml")); cp(@__FILE__,joinpath(directory,"prepare_development_full.jl"))
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"status"=>"fixed_before_inference",
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"baseline_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_manifest"])),
        "contract"=>contract_fingerprint(CONTRACT),"prepared_news_documents"=>length(audit),"stage_documents"=>length(eligible),
        "excluded_long_input_documents"=>length(long),"maximum_gemma_input_tokens"=>maximum(r["input_tokens"] for r in eligible),
        "selected_documents"=>[Dict("document_id"=>r["document_id"],"order"=>i) for (i,r) in enumerate(eligible)],
        "magnitude_funnel"=>funnel,"model_calls"=>0,"reserved_input_files_opened"=>0,"length_policy"=>PLAN["length_policy"],
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,n),ROOT),"bytes"=>filesize(joinpath(directory,n)),"sha256"=>digest(joinpath(directory,n))) for n in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["selection_manifest"]),"w")
    println(JSON3.write(Dict("prepared"=>length(audit),"stage"=>length(eligible),"excluded_long"=>length(long))))
end
main()
