#!/usr/bin/env julia
using Dates, JSON3, SHA, TOML

function check_prepared_material(args)
    length(args)==1 || error("Usage: julia --project=. scripts/check_prepared_material.jl DATA_ROOT")
    root=realpath(args[1])
    repo=normpath(joinpath(@__DIR__,".."))
    plan=TOML.parsefile(joinpath(repo,"config/preparation-v1.toml"))
    report=TOML.parsefile(joinpath(repo,plan["manifest_path"]))
    scoring=TOML.parsefile(joinpath(repo,"config/scoring-v1.toml"))
    @assert scoring["acceptance"]["status"]=="unset" && isempty(scoring["acceptance"]["targets"])
    @assert report["checks"]["model_calls"]==0
    for file in report["derived_files"]
        path=joinpath(root,file["path"])
        @assert filesize(path)==file["bytes"]
        @assert bytes2hex(open(sha256,path))==file["sha256"]
    end
    directory=joinpath(root,plan["output_directory"])
    readrows(path)=[JSON3.read(line) for line in eachline(path)]
    references=Dict(String(r["event_id"])=>r for r in readrows(joinpath(directory,"references.jsonl")))
    @assert length(references)==sum(p["reference_rows"] for p in report["reference_partitions"])
    episode_partition=Dict{String,String}()
    for reference in values(references)
        id,partition=String(reference["episode_id"]),String(reference["partition"])
        @assert get(episode_partition,id,partition)==partition
        episode_partition[id]=partition
    end
    text_hashes=Dict(p=>Set{String}() for p in ("development","evaluation"))
    news_urls=Dict(p=>Set{String}() for p in ("development","evaluation"))
    news_copies=Dict(p=>Set{String}() for p in ("development","evaluation"))
    metadata=Dict(String(r["document_id"])=>r for r in readrows(joinpath(directory,"selected-news-metadata.jsonl")))
    counts=Any[]
    for partition in ("development","evaluation")
        by_genre=Dict{String,Dict{String,Any}}()
        for genre in ("report","news")
            inputs=Dict{String,Any}()
            for input in readrows(joinpath(directory,partition,genre*"-inputs.jsonl"))
                @assert Set(String.(keys(input)))==Set(["document_id","genre","text"])
                id=String(input["document_id"])
                @assert !haskey(inputs,id)
                @assert !isempty(input["text"])
                inputs[id]=input
                push!(text_hashes[partition],bytes2hex(sha256(String(input["text"]))))
            end
            by_genre[genre]=inputs
            push!(counts,Dict("partition"=>partition,"genre"=>genre,"documents"=>length(inputs)))
        end
        for link in readrows(joinpath(directory,partition,"report-links.jsonl"))
            reference=references[String(link["event_id"])]
            @assert reference["partition"]==partition
            @assert reference["episode_id"]==link["episode_id"]
            @assert reference["sampled_episode"] && reference["narrative_eligible"]
            input=by_genre["report"][String(link["document_id"])]
            @assert input["text"]==reference["raw"]["EVENT_NARRATIVE"]
            @assert bytes2hex(sha256(String(input["text"])))==link["text_sha256"]
        end
        for record in values(metadata)
            record["partition"]==partition || continue
            id=String(record["canonical_document_id"])
            @assert haskey(by_genre["news"],id)
            @assert bytes2hex(sha256(String(by_genre["news"][id]["text"])))==record["input_sha256"]
            push!(news_urls[partition],String(record["url_key"]))
            push!(news_copies[partition],String(record["body_copy_hash"]))
        end
        for link in readrows(joinpath(directory,partition,"news-candidate-links.jsonl"))
            reference=references[String(link["event_id"])]
            @assert reference["partition"]==partition && reference["sampled_episode"]
            @assert reference["episode_id"]==link["episode_id"]
            @assert link["link_status"]=="date_place_candidate_only"
            article=metadata[String(link["source_document_id"])]
            @assert article["canonical_document_id"]==link["document_id"]
            published=Date(String(article["published_at_source"])[1:10])
            first_date,last_date=Date(reference["begin_date"]),Date(reference["end_date"])
            @assert first_date+Day(plan["news"]["first_publication_lag_days"])<=published<=last_date+Day(plan["news"]["last_publication_lag_days"])
            lag=Dates.value(published-first_date)
            @assert lag==link["lag_days"]
            bucket=lag<0 ? "minus_one" : lag<=1 ? "days_0_1" : lag<=7 ? "days_2_7" : lag<=30 ? "days_8_30" : "days_31_plus"
            @assert link["lag_bucket"]==bucket
            @assert haskey(by_genre["news"],String(link["document_id"]))
        end
    end
    for collection in (text_hashes,news_urls,news_copies)
        @assert isempty(intersect(collection["development"],collection["evaluation"]))
    end
    for field in plan["sampling"]["fields"]
        funnel=filter(r->r["field"]==field,report["magnitude_funnel"])
        @assert sum(r["reference_rows"] for r in funnel)==length(references)
        for row in funnel
            @assert row["development_rows"]+row["evaluation_rows"]+row["excluded_partition_rows"]==row["reference_rows"]
        end
    end
    println("Verified every prepared file checksum, whole-episode partitions, complete input/reference copies, candidate date windows and lag buckets, magnitude-funnel totals, and zero cross-partition input/URL/body overlap.")
    println("Acceptance targets remain unset. News links remain candidates; no model performance has been measured.")
    println(JSON3.write(counts))
end

abspath(PROGRAM_FILE)==(@__FILE__) && check_prepared_material(ARGS)
