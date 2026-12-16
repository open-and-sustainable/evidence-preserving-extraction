#!/usr/bin/env julia
include("run_attribution_pilot.jl")

const CERTAINTY_PROTOCOL = "config/direct-impact-causal-certainty-v1.toml"
const CERTAINTY_RUNNER = "scripts/run_causal_certainty.jl"

function prepare_certainty(data, directory, model, model_plan, plan, runtime, verifier, prompt, spec, identity)
    ispath(directory) && error("Output directory already exists: $directory")
    mkpath(dirname(directory))
    mktempdir(dirname(directory)) do working
        requests = mkpath(joinpath(working, "requests"))
        entries = Dict{String,Any}[]
        wrapper = verifier.baseline.config["source_text"]
        for pair in spec["pairs"], status in ("asserted", "suspected")
            id = pair["id"] * "-" * status
            source = pair["prefix"] * "\n" * pair[status] * "\n"
            request = request_for(model_plan["alias"], verifier.schema_id, verifier.contract["schema"],
                prompt, wrapper, source, runtime, runtime["request_policy"])
            path = joinpath(requests, "$id.json")
            save_json(path, request)
            push!(entries, Dict("document_id" => id, "request_sha256" => digest(path), "magnitude_buckets" => Dict()))
        end
        counter = joinpath(REPO, "scripts/count_direct_impact_requests.jl")
        tokenizer = joinpath(REPO, model_plan["tokenizer_manifest"])
        command = `$(Base.julia_cmd()) --startup-file=no --project=$REPO $counter $data $model $tokenizer $requests`
        counts = Dict(row["document_id"] => row["tokens"] for row in JSON.parse.(split(chomp(read(command, String)), '\n')))
        Set(keys(counts)) == Set(e["document_id"] for e in entries) || error("Token counts do not cover the pairs")
        for entry in entries
            entry["tokens"] = counts[entry["document_id"]]
        end
        save_json(joinpath(working, "requests.json"), entries)
        save_json(joinpath(working, "sample.json"), Dict("design" => spec["design"], "pairs" => spec["pairs"],
            "decision" => spec["decision"]))
        save_json(joinpath(working, "manifest.json"), merge(identity, Dict("stage" => "prepared",
            "prepared_at_utc" => string(now(UTC)), "requests_sha256" => digest(joinpath(working, "requests.json")),
            "sample_sha256" => digest(joinpath(working, "sample.json")))))
        mv(working, directory)
    end
end

function causal_certainty()
    length(ARGS) == 5 || error("Usage: run_causal_certainty.jl prepare|infer DATA_ROOT OUTPUT_DIRECTORY gemma|qwen weather_scope|causal_certainty")
    mode, data, output, model, arm = ARGS
    spec = TOML.parsefile(joinpath(REPO, CERTAINTY_PROTOCOL))
    arm in spec["arms"] || error("Unknown prompt arm: $arm")
    directory = abspath(output)
    eligibility = TOML.parsefile(joinpath(REPO, spec["eligibility_pilot"]))
    plan = TOML.parsefile(joinpath(REPO, eligibility["baseline"]))
    settings = plan["runtime"]
    model_plan = TOML.parsefile(joinpath(REPO, settings["model_plan"]))["models"][model]
    runtime = TOML.parsefile(joinpath(REPO, settings["request_policy"]))
    policy = runtime["request_policy"]
    schema = JSON.parsefile(joinpath(REPO, plan["schema"]))
    verifier = pilot_verifier(plan, eligibility, schema)
    identity = provenance(plan, model_plan, model)
    identity["protocol"] = spec["version"]
    identity["partition"] = "synthetic_diagnostic"
    identity["arm"] = arm
    identity["verifier"] = eligibility["verifier_version"]
    for file in (CERTAINTY_PROTOCOL, CERTAINTY_RUNNER, spec["eligibility_pilot"], PILOT_RUNNER,
                 eligibility["extraction_protocol_addition"], spec["certainty_addition"])
        identity["files"][file] = digest(joinpath(REPO, file))
    end
    if mode == "prepare"
        prompt = read(joinpath(REPO, plan["extraction_protocol"]), String) * "\n" *
            read(joinpath(REPO, eligibility["extraction_protocol_addition"]), String)
        if arm == "causal_certainty"
            prompt *= "\n" * read(joinpath(REPO, spec["certainty_addition"]), String)
        end
        prompt *= "\nJSON schema\n" * read(joinpath(REPO, plan["schema"]), String)
        prepare_certainty(data, directory, model, model_plan, plan, runtime, verifier, prompt, spec, identity)
    elseif mode == "infer"
        output_policy = load_output_policy_v2(joinpath(REPO, settings["output_policy"]), policy)
        infer(directory, settings, model_plan, policy, output_policy, verifier, identity)
    else
        error("Unknown certainty pilot stage: $mode")
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && causal_certainty()
