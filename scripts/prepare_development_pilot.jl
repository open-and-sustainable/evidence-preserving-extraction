#!/usr/bin/env julia
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_development_pilot.jl DATA_ROOT")
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","GemmaTokenizer.jl"))
using .GemmaTokenizer
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","DevelopmentPilot.jl"))
using .ExtractionContract, .DevelopmentPilot
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-pilot-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
save_json(path,value)=open(io->JSON3.pretty(io,value),path,"w")
function main()
    directory=joinpath(ROOT,PLAN["cohort_directory"])
    ispath(directory) && error("Cohort already exists; verify its manifest instead of resampling")
    prepared=joinpath(ROOT,PLAN["prepared_directory"])
    provenance=TOML.parsefile(joinpath(REPO,PLAN["preparation_manifest"]))
    files=["development/news-inputs.jsonl","development/report-inputs.jsonl","development/news-candidate-links.jsonl","development/report-links.jsonl","references.jsonl","selected-news-metadata.jsonl"]
    for name in files
        relative=joinpath(PLAN["prepared_directory"],name)
        pin=only(filter(f->f["path"]==relative,provenance["derived_files"]))
        path=joinpath(ROOT,relative)
        filesize(path)==pin["bytes"] && digest(path)==pin["sha256"] || error("Prepared artifact changed: $name")
    end
    # Read development reference rows only into the cohort; no evaluation input files.
    refs=Dict(x["event_id"]=>x for x in jsonlines(joinpath(prepared,"references.jsonl")) if x["partition"]=="development")
    metadata=Dict(x["document_id"]=>x for x in jsonlines(joinpath(prepared,"selected-news-metadata.jsonl")) if x["partition"]=="development")
    links=[jsonlines(joinpath(prepared,"development/report-links.jsonl"));jsonlines(joinpath(prepared,"development/news-candidate-links.jsonl"))]
    inputs=[jsonlines(joinpath(prepared,"development/report-inputs.jsonl"));jsonlines(joinpath(prepared,"development/news-inputs.jsonl"))]
    all(Set(keys(doc))==Set(["document_id","genre","text"]) for doc in inputs) || error("Unexpected metadata in model input")
    count_tokens=token_counter(ROOT,joinpath(REPO,PLAN["tokenizer_manifest"]))
    rows=Dict{String,Any}[]
    for input in inputs
        id=input["document_id"]
        related=filter(link->link["document_id"]==id,links)
        event_ids=sort(unique(link["event_id"] for link in related))
        all(haskey(refs,event) for event in event_ids) || error("Non-development reference in candidate links")
        buckets=Dict(field=>sort(unique(refs[event]["buckets"][field] for event in event_ids)) for field in DevelopmentPilot.FIELDS)
        input_tokens=count_tokens(render_messages(CONTRACT,input["text"]))
        push!(rows,Dict("document_id"=>id,"genre"=>input["genre"],"input_sha256"=>bytes2hex(sha256(input["text"])),
            "input_characters"=>length(input["text"]),"input_tokens"=>input_tokens,"length_eligible"=>input_tokens<=PLAN["maximum_input_tokens"],
            "episode_ids"=>sort(unique(link["episode_id"] for link in related)),"event_ids"=>event_ids,"buckets"=>buckets,
            "unscreened"=>input["genre"]=="news" && occursin("unscreened",metadata[id]["roles"])))
    end
    eligible=filter(row->row["length_eligible"],rows)
    reports=select_documents(filter(row->row["genre"]=="noaa_event_narrative",eligible),PLAN["report_positive_slots"],PLAN["report_documents"],PLAN["selection_salt"]*":reports")
    news=select_documents(filter(row->row["genre"]=="news" && !row["unscreened"] && !isempty(row["episode_ids"]),eligible),PLAN["news_positive_slots"],PLAN["candidate_news_documents"],PLAN["selection_salt"]*":candidate-news")
    controls=select_documents(filter(row->row["genre"]=="news" && row["unscreened"],eligible),String[],PLAN["unscreened_news_documents"],PLAN["selection_salt"]*":unscreened-news")
    # Alternate source genres early in the staged runtime diagnostic.
    selected=Dict{String,Any}[]
    for i in 1:max(length(reports),length(news)+length(controls))
        i<=length(reports) && push!(selected,reports[i])
        i<=length(news)+length(controls) && push!(selected,[news;controls][i])
    end
    ids=Set(row["document_id"] for row in selected)
    mkpath(directory)
    for name in ("inputs.jsonl","sidecars.jsonl")
        open(joinpath(directory,name),"w") do io
            for row in selected
                doc=only(filter(doc->doc["document_id"]==row["document_id"],inputs))
                value=name=="inputs.jsonl" ? doc : merge(row,Dict("links"=>filter(link->link["document_id"]==row["document_id"],links),"news_metadata"=>get(metadata,row["document_id"],nothing)))
                println(io,JSON3.write(value))
            end
        end
    end
    open(joinpath(directory,"references.jsonl"),"w") do io
        for event in sort(unique(vcat([row["event_ids"] for row in selected]...)))
            println(io,JSON3.write(refs[event]))
        end
    end
    save_json(joinpath(directory,"all-development-length-audit.json"),rows)
    funnel=magnitude_funnel(rows,ids)
    save_json(joinpath(directory,"magnitude-funnel.json"),funnel)
    cp(joinpath(REPO,CONFIG),joinpath(directory,"selection-config.toml"))
    cp(@__FILE__,joinpath(directory,"prepare_development_pilot.jl"))
    cp(joinpath(REPO,"src/DevelopmentPilot.jl"),joinpath(directory,"DevelopmentPilot.jl"))
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"status"=>"fixed_before_inference",
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"baseline_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_manifest"])),
        "preparation_manifest_sha256"=>digest(joinpath(REPO,PLAN["preparation_manifest"])),"tokenizer_manifest_sha256"=>digest(joinpath(REPO,PLAN["tokenizer_manifest"])),
        "prepared_development_documents"=>length(rows),"length_eligible_documents"=>length(eligible),"length_excluded_documents"=>length(rows)-length(eligible),
        "news_documents"=>length(news)+length(controls),"narrative_documents"=>length(reports),"unscreened_news_documents"=>length(controls),
        "selected_documents"=>selected,"magnitude_funnel"=>funnel,"maximum_input_tokens"=>PLAN["maximum_input_tokens"],
        "model_calls"=>0,"reserved_input_files_opened"=>0,"selection_policy"=>PLAN["selection_policy"],"length_policy"=>PLAN["length_policy"],
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,name),ROOT),"bytes"=>filesize(joinpath(directory,name)),"sha256"=>digest(joinpath(directory,name))) for name in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["selection_manifest"]),"w")
    println(JSON3.write(Dict("documents"=>length(selected),"length_excluded"=>length(rows)-length(eligible),"maximum_selected_tokens"=>maximum(row["input_tokens"] for row in selected),"manifest"=>PLAN["selection_manifest"])))
end
main()
