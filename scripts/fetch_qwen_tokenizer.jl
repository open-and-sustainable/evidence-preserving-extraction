#!/usr/bin/env julia
using Dates, Downloads, JSON3, SHA, TOML
length(ARGS)==1 || error("Usage: julia --project=. scripts/fetch_qwen_tokenizer.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/qwen-comparison-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
function main()
    manifest_path=joinpath(REPO,PLAN["tokenizer_manifest"])
    if isfile(manifest_path)
        manifest=TOML.parsefile(manifest_path)
        manifest["revision"]==PLAN["tokenizer_revision"] || error("Tokenizer revision changed")
        for file in manifest["files"]
            path=joinpath(ROOT,file["path"])
            filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Tokenizer artifact changed")
        end
        println("Verified existing pinned Qwen tokenizer"); return
    end
    directory=joinpath(ROOT,"models/Qwen3.8-27B/tokenizer",PLAN["tokenizer_revision"]); mkpath(directory)
    files=Dict{String,Any}[]
    for name in PLAN["tokenizer_files"]
        path=joinpath(directory,name)
        url="https://huggingface.co/$(PLAN["tokenizer_model"])/resolve/$(PLAN["tokenizer_revision"])/$name"
        temporary=path*".partial"
        try
            Downloads.download(url,temporary); mv(temporary,path;force=true)
        finally
            isfile(temporary) && rm(temporary)
        end
        push!(files,Dict("name"=>name,"path"=>relpath(path,ROOT),"url"=>url,"bytes"=>filesize(path),"sha256"=>digest(path)))
        println("Saved $name ($(filesize(path)) bytes)")
    end
    report=Dict("model"=>PLAN["tokenizer_model"],"revision"=>PLAN["tokenizer_revision"],"downloaded_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"fetcher_sha256"=>digest(@__FILE__),"model_calls"=>0,"files"=>files)
    open(io->TOML.print(io,report;sorted=true),manifest_path,"w")
end
main()
