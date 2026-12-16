#!/usr/bin/env julia
using Dates, JSON3, SHA, TOML
length(ARGS)==1 || error("Usage: julia --project=. scripts/export_pilot_findings.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-pilot-v1-observations.toml"
digest(path)=bytes2hex(open(sha256,path))
function strings(value)
    value isa AbstractString && return [String(value)]
    value isa AbstractDict && return vcat([strings(v) for v in values(value)]...)
    value isa AbstractVector && return isempty(value) ? String[] : vcat(strings.(value)...)
    String[]
end
function main()
    plan=TOML.parsefile(joinpath(REPO,CONFIG))
    rows=Dict{String,Any}[]; manifests=Dict{String,Any}[]
    for (run_name,cohort_name) in (("gemma-development-pilot-v1","development-pilot-v1"),("gemma-development-news-pilot-v1","development-news-pilot-v1"))
        relative="sources/"*run_name*".toml"
        run=TOML.parsefile(joinpath(REPO,relative))
        for file in run["artifacts"]
            path=joinpath(ROOT,file["path"])
            filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Run artifact changed")
        end
        push!(manifests,Dict("path"=>relative,"sha256"=>digest(joinpath(REPO,relative))))
        inputs=Dict(row["document_id"]=>row for row in (JSON3.read(line,Dict{String,Any}) for line in eachline(joinpath(ROOT,"experiments",cohort_name,"cohort/inputs.jsonl"))))
        for observation in plan["observations"]
            id=observation["document_id"]
            haskey(inputs,id) || continue
            source=inputs[id]["text"]
            occursin(observation["source_evidence"],source) || error("Observation source quote is not exact: $id")
            path=joinpath(ROOT,run["run_directory"],"documents",id,"provider-response.json")
            response=JSON3.read(read(path,String),Dict{String,Any})
            output=JSON3.read(only(response["choices"])["message"]["content"],Dict{String,Any})
            if haskey(observation,"model_evidence")
                observation["model_evidence"] in strings(output) || error("Observation model quote is not in the saved output: $id")
            end
            push!(rows,merge(observation,Dict("cohort"=>cohort_name,"source_text_sha256"=>bytes2hex(sha256(source)),
                "response_sha256"=>digest(path),"human_adjudication"=>"not_performed","reviewer"=>"assistant_provisional")))
        end
    end
    length(rows)==length(plan["observations"]) || error("Observation is not in either saved cohort")
    cohort=TOML.parsefile(joinpath(REPO,"sources/development-pilot-v1-cohort.toml"))
    audit_pin=only(filter(file->endswith(file["path"],"all-development-length-audit.json"),cohort["artifacts"]))
    digest(joinpath(ROOT,audit_pin["path"]))==audit_pin["sha256"] || error("Whole-document token audit changed")
    audit=JSON3.read(read(joinpath(ROOT,audit_pin["path"]),String),Vector{Dict{String,Any}})
    profiles=Dict{String,Any}[]
    for genre in ("news","noaa_event_narrative")
        tokens=sort([row["input_tokens"] for row in audit if row["genre"]==genre])
        push!(profiles,Dict("genre"=>genre,"documents"=>length(tokens),"median_nearest_rank_input_tokens"=>tokens[cld(length(tokens),2)],
            "p95_nearest_rank_input_tokens"=>tokens[cld(95*length(tokens),100)],"maximum_input_tokens"=>last(tokens),
            "fits_32768_with_8192_output_and_256_margin"=>count(n->n+8448<=32768,tokens),
            "fits_49152_with_8192_output_and_256_margin"=>count(n->n+8448<=49152,tokens),
            "excluded_by_pilot_6144_input_limit"=>count(>(6144),tokens)))
    end
    directory=joinpath(ROOT,"experiments/development-pilot-v1/findings")
    mkpath(directory)
    open(io->JSON3.pretty(io,Dict("observations"=>rows,"purpose"=>plan["purpose"],"human_adjudication"=>"not_performed")),joinpath(directory,"assistant-observations.json"),"w")
    cp(joinpath(REPO,CONFIG),joinpath(directory,"observations-config.toml");force=true)
    cp(@__FILE__,joinpath(directory,"export_pilot_findings.jl");force=true)
    report=Dict("version"=>plan["version"],"created_at_utc"=>string(now(UTC)),"status"=>plan["status"],
        "human_adjudication"=>"not_performed","baseline_changed"=>false,"observation_count"=>length(rows),
        "run_manifests"=>manifests,"config_sha256"=>digest(joinpath(REPO,CONFIG)),
        "frozen_baseline_context_profiles"=>profiles,"input_token_audit"=>audit_pin,"long_input_stability_verified"=>false,
        "category_counts"=>Dict(category=>count(row->row["category"]==category,rows) for category in sort(unique(row["category"] for row in rows))),
        "decision"=>"insufficient_evidence_for_fine_tuning_or_acceptance; test model/prompt sensitivity on the same cases, and repair reference-linking/checker limitations before final scoring",
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,name),ROOT),"bytes"=>filesize(joinpath(directory,name)),"sha256"=>digest(joinpath(directory,name))) for name in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,"sources/development-pilot-v1-findings.toml"),"w")
    println(JSON3.write(Dict("observations"=>length(rows),"status"=>report["status"])))
end
main()
