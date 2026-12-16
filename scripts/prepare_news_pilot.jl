#!/usr/bin/env julia
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_news_pilot.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/development-news-pilot-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
const CONTRACT=verify_frozen_contract(PLAN["baseline_manifest"])
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function main()
    parent=TOML.parsefile(joinpath(REPO,PLAN["parent_selection_manifest"]))
    for file in parent["artifacts"]
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Parent cohort artifact changed")
    end
    parent_config=only(filter(f->endswith(f["path"],"selection-config.toml"),parent["artifacts"]))
    audit_file=only(filter(f->endswith(f["path"],"all-development-length-audit.json"),parent["artifacts"]))
    excluded=Set(row["document_id"] for row in parent["selected_documents"])
    audit=JSON3.read(read(joinpath(ROOT,audit_file["path"]),String),Vector{Dict{String,Any}})
    audit=filter(row->row["genre"]=="news",audit)
    prepared=joinpath(ROOT,PLAN["prepared_directory"])
    provenance=TOML.parsefile(joinpath(REPO,PLAN["preparation_manifest"]))
    for name in ["development/news-inputs.jsonl","development/news-candidate-links.jsonl","selected-news-metadata.jsonl","references.jsonl"]
        file=only(filter(f->f["path"]==joinpath(PLAN["prepared_directory"],name),provenance["derived_files"]))
        path=joinpath(ROOT,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Prepared artifact changed")
    end
    metadata=Dict(row["document_id"]=>row for row in jsonlines(joinpath(prepared,"selected-news-metadata.jsonl")) if row["partition"]=="development")
    regex=Regex(PLAN["title_cue_regex"],"i")
    for row in audit
        row["headline_cue"]=occursin(regex,metadata[row["document_id"]]["title"])
        row["previously_selected"]=row["document_id"] in excluded
        row["length_eligible"]=row["input_tokens"]<=PLAN["maximum_input_tokens"]
    end
    eligible=filter(row->row["headline_cue"] && row["length_eligible"] && !row["previously_selected"],audit)
    sort!(eligible;by=row->bytes2hex(sha256(PLAN["selection_salt"]*"\0"*row["document_id"])))
    length(eligible)>=PLAN["documents"] || error("Not enough eligible weather-cued documents")
    selected=deepcopy(first(eligible,PLAN["documents"]))
    for row in selected; row["selection_reason"]="salted_hash_among_headline_cues"; end
    ids=Set(row["document_id"] for row in selected)
    links=jsonlines(joinpath(prepared,"development/news-candidate-links.jsonl"))
    inputs=Dict(row["document_id"]=>row for row in jsonlines(joinpath(prepared,"development/news-inputs.jsonl")))
    refs=Dict(row["event_id"]=>row for row in jsonlines(joinpath(prepared,"references.jsonl")) if row["partition"]=="development")
    directory=joinpath(ROOT,PLAN["cohort_directory"])
    ispath(directory) && error("Supplement cohort already exists; do not resample")
    mkpath(directory)
    open(joinpath(directory,"inputs.jsonl"),"w") do io
        for row in selected
            input=inputs[row["document_id"]]
            bytes2hex(sha256(input["text"]))==row["input_sha256"] || error("Source text changed")
            println(io,JSON3.write(input))
        end
    end
    open(joinpath(directory,"sidecars.jsonl"),"w") do io
        for row in selected
            println(io,JSON3.write(merge(row,Dict("links"=>filter(link->link["document_id"]==row["document_id"],links),"news_metadata"=>metadata[row["document_id"]]))))
        end
    end
    open(joinpath(directory,"references.jsonl"),"w") do io
        for event in sort(unique(vcat([row["event_ids"] for row in selected]...)))
            println(io,JSON3.write(refs[event]))
        end
    end
    funnel=Dict{String,Any}[]
    for field in keys(first(audit)["buckets"]), bucket in ["missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]
        pool=filter(row->bucket in row["buckets"][field],audit)
        push!(funnel,Dict("field"=>field,"bucket"=>bucket,"prepared_documents"=>length(pool),
            "headline_cue_documents"=>count(row->row["headline_cue"],pool),
            "eligible_documents"=>count(row->row["headline_cue"] && row["length_eligible"] && !row["previously_selected"],pool),
            "selected_documents"=>count(row->row["document_id"] in ids,pool)))
    end
    open(io->JSON3.pretty(io,audit),joinpath(directory,"headline-and-length-audit.json"),"w")
    open(io->JSON3.pretty(io,funnel),joinpath(directory,"magnitude-funnel.json"),"w")
    cp(joinpath(REPO,CONFIG),joinpath(directory,"selection-config.toml"))
    cp(@__FILE__,joinpath(directory,"prepare_news_pilot.jl"))
    report=Dict("version"=>PLAN["version"],"created_at_utc"=>string(now(UTC)),"status"=>"fixed_before_supplement_inference",
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"baseline_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_manifest"])),
        "parent_selection_manifest_sha256"=>digest(joinpath(REPO,PLAN["parent_selection_manifest"])),
        "selected_documents"=>selected,"magnitude_funnel"=>funnel,"prepared_news_documents"=>length(audit),
        "headline_cue_documents"=>count(row->row["headline_cue"],audit),"eligible_documents"=>length(eligible),
        "news_documents"=>length(selected),"narrative_documents"=>0,"model_calls"=>0,"reserved_input_files_opened"=>0,
        "selection_policy"=>PLAN["selection_policy"],"length_policy"=>PLAN["length_policy"],
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,name),ROOT),"bytes"=>filesize(joinpath(directory,name)),"sha256"=>digest(joinpath(directory,name))) for name in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["selection_manifest"]),"w")
    println(JSON3.write(Dict("eligible"=>length(eligible),"selected"=>length(selected),"titles"=>[metadata[row["document_id"]]["title"] for row in selected])))
end
main()
