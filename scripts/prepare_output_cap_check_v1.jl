#!/usr/bin/env julia
# Fix the documents, input bounds, expected native prompt-token counts and output caps of
# output-cap-check-v1 before any inference. Documents are the development answers cut off at the
# frozen output reserve (chosen from run outcomes only). No tokenizer library and no model call:
# development-full documents keep their development-full-v5 bound and count; development-money
# documents add the bytes v5 adds over v4 to their bound, and the per-model constant difference
# between development-full-v5 and development-full-v4 counts to their recorded count.
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__,"..","src","ExtractionContract.jl"))
include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
include(joinpath(@__DIR__,"..","src","OutputPolicy.jl"))
using .ExtractionContract, .PromptExperiment, .OutputPolicy
length(ARGS)==1 || error("Usage: julia --project=. scripts/prepare_output_cap_check_v1.jl DATA_ROOT")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(only(ARGS))
const CONFIG="config/diagnostics/output-cap-check-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
digest(path)=bytes2hex(open(sha256,path))
jsonlines(path)=[JSON3.read(line,Dict{String,Any}) for line in eachline(path)]
function verified_run(path,contract,settings)
    run=TOML.parsefile(joinpath(REPO,path))
    run["status"]=="completed" || error("$path is not complete")
    run["contract"]==contract_fingerprint(contract) || error("$path used another protocol")
    run["model"]["digest"]==settings["digest"] || error("$path used another model")
    run
end
function verified_artifacts(manifest)
    for file in manifest["artifacts"]
        path=joinpath(ROOT,file["path"]); filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("$(file["path"]) changed")
    end
end
function main()
    isfile(joinpath(REPO,PLAN["token_manifest"])) && error("Output-cap check already prepared")
    contract=verify_frozen_contract(PLAN["baseline_manifest"]); policy=contract.config["request_policy"]
    digest(joinpath(REPO,"src/ExtractionContractV2.jl"))==digest(joinpath(REPO,contract.config["validator_v2_snapshot"])) || error("v2 validator differs from its frozen snapshot")
    output=load_output_policy(joinpath(REPO,PLAN["output_policy"]),policy)
    base=render_prompt(contract)
    v5=load_units_protocol(REPO,PLAN["variant_manifest"],PLAN["variant_configuration"],base)
    # Per-model constant: development-full-v5 minus development-full-v4 native prompt tokens.
    delta=Dict{String,Int}()
    for (model,settings) in PLAN["models"]
        v4=verified_run(settings["v4_manifest"],contract,settings); v5run=verified_run(settings["v5_manifest"],contract,settings)
        n4=Dict(r["document_id"]=>r["usage"]["prompt_tokens"] for r in v4["document_results"])
        differences=Set(r["usage"]["prompt_tokens"]-n4[r["document_id"]] for r in v5run["document_results"])
        length(differences)==1 || error("$model: development-full-v5 minus v4 prompt tokens is not one constant: $differences")
        delta[model]=only(differences)
    end
    rows=Dict{String,Any}[]
    for source in PLAN["sources"]
        cohort=TOML.parsefile(joinpath(REPO,source["selection_manifest"]))
        cohort["config_sha256"]==digest(joinpath(REPO,source["selection_configuration"])) || error("$(source["name"]) selection configuration changed")
        verified_artifacts(cohort)
        tokens=TOML.parsefile(joinpath(REPO,source["token_manifest"])); verified_artifacts(tokens)
        sidecars=Dict(r["document_id"]=>r for r in jsonlines(joinpath(ROOT,source["token_directory"],"tokens.jsonl")))
        inputs=Dict(i["document_id"]=>i for i in jsonlines(joinpath(ROOT,source["cohort_directory"],"inputs.jsonl")))
        protocol=source["protocol"]=="v5" ? v5 : load_units_protocol(REPO,source["variant_manifest"],source["variant_configuration"],base)
        added=sizeof(v5)-sizeof(protocol); added>=0 || error("v5 is shorter than the $(source["name"]) protocol")
        for (model,settings) in PLAN["models"]
            run=verified_run(source[model],contract,settings)
            for r in run["document_results"]
                failed=[k for (k,v) in get(r,"runtime_checks",Dict()) if !v]
                r["status"]=="runtime_protocol_issue" && failed==["finished_normally"] && r["usage"]["completion_tokens"]==policy["output_reserve_tokens"] || continue
                id=r["document_id"]; bound=sidecars[id][settings["token_field"]]+added
                expected=r["usage"]["prompt_tokens"]+(source["protocol"]=="v5" ? 0 : delta[model])
                expected<=bound || error("$model $id: expected count above its bound")
                request=replace_protocol(render_request(contract,inputs[id]["text"];model=settings["alias"]),base,v5)
                capped=apply_output_policy(request,output,policy,bound)
                push!(rows,Dict{String,Any}("model"=>model,"source"=>source["name"],"source_order"=>r["order"],"document_id"=>id,
                    "input_token_bound"=>bound,"expected_native_prompt_tokens"=>expected,"max_tokens"=>capped["max_tokens"],
                    "cut_off_completion_tokens"=>r["usage"]["completion_tokens"],"cut_off_wall_seconds"=>r["wall_seconds"]))
            end
        end
    end
    sort!(rows,by=r->(r["model"],r["source"],r["source_order"]))
    directory=joinpath(ROOT,PLAN["token_directory"]); ispath(directory) && error("Token directory already exists"); mkpath(directory)
    open(io->foreach(r->println(io,JSON3.write(r)),rows),joinpath(directory,"tokens.jsonl"),"w")
    report=Dict("version"=>PLAN["version"],"status"=>"fixed_before_inference","created_at_utc"=>string(now(UTC)),
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"contract"=>contract_fingerprint(contract),"preparer_sha256"=>digest(@__FILE__),
        "variant_manifest_sha256"=>digest(joinpath(REPO,PLAN["variant_manifest"])),"variant_prompt_sha256"=>bytes2hex(sha256(v5)),
        "output_policy_sha256"=>digest(joinpath(REPO,PLAN["output_policy"])),"output_policy_module_sha256"=>digest(joinpath(REPO,"src/OutputPolicy.jl")),
        "source_manifest_sha256"=>Dict(s["name"]*"/"*m=>digest(joinpath(REPO,s[m])) for s in PLAN["sources"] for m in keys(PLAN["models"])),
        "v5_minus_v4_native_prompt_tokens"=>delta,"documents"=>Dict(m=>count(r->r["model"]==m,rows) for m in keys(PLAN["models"])),
        "model_calls"=>0,"reserved_input_files_opened"=>0,"tokenizer_library_used"=>false,
        "artifacts"=>[Dict("path"=>relpath(joinpath(directory,n),ROOT),"bytes"=>filesize(joinpath(directory,n)),"sha256"=>digest(joinpath(directory,n))) for n in sort(readdir(directory))])
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["token_manifest"]),"w")
    for r in rows; println(rpad(r["model"],6),rpad(r["source"],22),r["document_id"][1:12]," bound ",r["input_token_bound"]," expected ",r["expected_native_prompt_tokens"]," max_tokens ",r["max_tokens"]); end
    println("Fixed $(length(rows)) cut-off answers; v5 minus v4 prompt tokens $(delta). No model called.")
end
main()
