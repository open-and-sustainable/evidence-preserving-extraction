isdefined(Main,:PromptExperiment) || include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
isdefined(Main,:OutputPolicyV2) || include(joinpath(@__DIR__,"..","src","OutputPolicyV2.jl"))
include(joinpath(@__DIR__,"..","src","EvaluationProtocol.jl"))
using .EvaluationProtocol
@testset "Frozen artifacts and execution environment are distinguished" begin
    lock="sources/evaluation-protocol-v1-frozen.toml"
    if isfile(joinpath(@__DIR__,"..",lock))
        repo=normpath(joinpath(@__DIR__,".."))
        saved=TOML.parsefile(joinpath(repo,lock))
        protocol=TOML.parsefile(joinpath(repo,saved["protocol_path"]))
        baseline=TOML.parsefile(joinpath(repo,protocol["extraction"]["baseline_manifest"]))
        for file in [saved["files"];baseline["files"]]
            path=joinpath(repo,file["path"])
            @test isfile(path) && filesize(path)==file["bytes"] && ExtractionContract.file_digest(path)==file["sha256"]
        end
        contract=load_contract(joinpath(repo,baseline["config_path"]))
        current=contract_fingerprint(contract)
        runtime_keys=Set(["project_sha256","julia_manifest_sha256","julia_version"])
        @test all(current[key]==value for (key,value) in baseline["contract"] if key ∉ runtime_keys)
        if current==baseline["contract"]
            frozen=verify_evaluation_protocol(lock)
            @test frozen.protocol["status"]=="frozen"
            r=render_evaluation_request(frozen,"  A whole document.\n","qwen")
            @test r["messages"][1]["content"]==frozen.extraction_protocol && r["max_tokens"]==frozen.output_policy["base_output_tokens"]
        else
            # A Julia-only environment must never be claimed as the old recorded runtime.
            failure=try
                verify_evaluation_protocol(lock)
                nothing
            catch error
                error
            end
            @test failure isa ErrorException && occursin("Frozen implementation or environment changed",failure.msg)
            extraction=read(joinpath(repo,saved["extraction_protocol_path"]),String)
            request=replace_protocol(render_request(contract,"  A whole document.\n";
                model=protocol["models"]["qwen"]["alias"]),render_prompt(contract),extraction)
            @test request["messages"][1]["content"]==extraction
        end
    else
        @test_skip "evaluation-protocol-v1 is not frozen yet"
    end
end
