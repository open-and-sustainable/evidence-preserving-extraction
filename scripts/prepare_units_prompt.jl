#!/usr/bin/env julia
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
using .ExtractionContract
const REPO=normpath(joinpath(@__DIR__,".."))
const CONFIG=isempty(ARGS) ? "config/prompt-variants/units-clarification-v1.toml" : only(ARGS)
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
function main()
    baseline=verify_frozen_contract(PLAN["baseline_manifest"])
    directory=joinpath(REPO,PLAN["output_directory"]); mkpath(directory)
    protocol=render_prompt(baseline)*"\n"*PLAN["instruction"]
    source=PLAN["preview_source_text"]
    original=render_request(baseline,source)
    preview=deepcopy(original)
    preview["messages"][1]["content"]=protocol
    restored=deepcopy(preview); restored["messages"][1]["content"]=original["messages"][1]["content"]
    restored==original || error("Draft changes more than the Extraction protocol message")
    write(joinpath(directory,"extraction-protocol.txt"),protocol)
    open(io->JSON3.pretty(io,preview),joinpath(directory,"request-preview.json"),"w")
    report=Dict("version"=>PLAN["version"],"status"=>"prepared_not_run","created_at_utc"=>string(now(UTC)),"prompt_version"=>PLAN["prompt_version"],
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"baseline_manifest_sha256"=>digest(joinpath(REPO,PLAN["baseline_manifest"])),
        "preparer_sha256"=>digest(@__FILE__),"base_prompt_sha256"=>bytes2hex(sha256(render_prompt(baseline))),
        "variant_prompt_sha256"=>bytes2hex(sha256(protocol)),"only_extraction_protocol_message_changes"=>true,
        "model_calls"=>0,"corpus_documents_read"=>0,"reserved_input_files_opened"=>0,
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,name),REPO),"bytes"=>filesize(joinpath(directory,name)),"sha256"=>digest(joinpath(directory,name))) for name in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["manifest_path"]),"w")
    println("Prepared $(PLAN["prompt_version"]); no model called. Only the Extraction protocol message changes.")
end
main()
