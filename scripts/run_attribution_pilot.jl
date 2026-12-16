#!/usr/bin/env julia
include("run_direct_impact.jl")

const PILOT = "config/direct-impact-attribution-pilot-v1.toml"
const PILOT_RUNNER = "scripts/run_attribution_pilot.jl"

function pilot_verifier(plan, spec, schema)
    versioned = deepcopy(plan)
    versioned["version"] = spec["verifier_version"]
    markers = versioned["verification"]["qualification_markers"]
    for (kind, pattern) in spec["qualification_markers"]
        markers[kind] = "(?:$(markers[kind]))|(?:$pattern)"
    end
    direct_verifier(REPO, versioned, schema)
end

function baseline_index(directory, model)
    manifest = JSON.parsefile(joinpath(directory, "manifest.json"))
    manifest["protocol"] == "direct-impact-v1" && manifest["partition"] == "development" &&
        manifest["stage"] == "prepared" && manifest["model_key"] == model || error("Expected the saved development run for $model")
    for file in ("sample", "requests")
        digest(joinpath(directory, "$file.json")) == manifest[file * "_sha256"] || error("Baseline $file changed")
    end
    index = Dict(entry["document_id"] => entry for entry in JSON.parsefile(joinpath(directory, "requests.json")))
    (; manifest, index)
end

function prepare_pilot(data, directory, baseline, model, model_plan, plan, spec, identity)
    ispath(directory) && error("Pilot directory already exists: $directory")
    saved = baseline_index(baseline, model)
    saved.manifest["model_digest"] == model_plan["digest"] || error("Baseline model digest differs")
    key = plan["extraction_protocol"]
    saved.manifest["files"][key] == digest(joinpath(REPO, key)) || error("Baseline Extraction protocol changed")
    raw_prompt = read(joinpath(REPO, key), String)
    schema_tail = "\nJSON schema\n" * read(joinpath(REPO, plan["schema"]), String)
    addition = read(joinpath(REPO, spec["extraction_protocol_addition"]), String)
    mkpath(dirname(directory))
    mktempdir(dirname(directory)) do working
        requests = mkpath(joinpath(working, "requests"))
        entries = Dict{String,Any}[]
        ids = sort!(collect(keys(spec["cases"])))
        for id in ids
            original = joinpath(baseline, "requests", "$id.json")
            entry = deepcopy(saved.index[id])
            digest(original) == entry["request_sha256"] || error("Baseline request changed: $id")
            request = JSON.parsefile(original)
            request["messages"][1]["content"] == raw_prompt * schema_tail || error("Unexpected original Extraction protocol: $id")
            request["messages"][1]["content"] = raw_prompt * "\n" * addition * schema_tail
            prepared = joinpath(requests, "$id.json")
            save_json(prepared, request)
            entry["baseline_request_sha256"] = entry["request_sha256"]
            entry["request_sha256"] = digest(prepared)
            push!(entries, entry)
        end
        counter = joinpath(REPO, "scripts/count_direct_impact_requests.jl")
        tokenizer = joinpath(REPO, model_plan["tokenizer_manifest"])
        command = `$(Base.julia_cmd()) --startup-file=no --project=$REPO $counter $data $model $tokenizer $requests`
        counts = Dict(row["document_id"] => row["tokens"] for row in JSON.parse.(split(chomp(read(command, String)), '\n')))
        Set(keys(counts)) == Set(ids) || error("Token counts do not cover the pilot")
        for entry in entries
            entry["tokens"] = counts[entry["document_id"]]
        end
        save_json(joinpath(working, "requests.json"), entries)
        save_json(joinpath(working, "sample.json"), Dict("cases" => spec["cases"], "selection" => spec["selection"],
            "baseline_manifest_sha256" => digest(joinpath(baseline, "manifest.json")),
            "baseline_run_results_sha256" => digest(joinpath(baseline, "run-results.json"))))
        save_json(joinpath(working, "manifest.json"), merge(identity, Dict("stage" => "prepared",
            "prepared_at_utc" => string(now(UTC)), "requests_sha256" => digest(joinpath(working, "requests.json")),
            "sample_sha256" => digest(joinpath(working, "sample.json")))))
        mv(working, directory)
    end
end

function replay_bounds(directory, baseline, model, verifier, identity, spec)
    saved = baseline_index(baseline, model)
    summary_path = joinpath(baseline, "run-results.json")
    summary = JSON.parsefile(summary_path)
    replayed = Dict{String,Any}()
    for (id, result) in summary
        result["status"] == "review" || id in keys(spec["cases"]) || continue
        original = joinpath(baseline, "requests", "$id.json")
        digest(original) == saved.index[id]["request_sha256"] || error("Baseline request changed: $id")
        response_sha = result["response_sha256"]
        paths = [joinpath(baseline, "results", id, pass) for pass in ("first-pass", "escalation")]
        pass = first(path for path in paths if isfile(joinpath(path, "response.json")) &&
            digest(joinpath(path, "response.json")) == response_sha)
        request = JSON.parsefile(joinpath(pass, "request.json"))
        original_request = JSON.parsefile(original)
        original_request["max_tokens"] = result["max_tokens"]
        request == original_request || error("Selected baseline request differs: $id")
        verification_path = joinpath(pass, "verification.json")
        digest(verification_path) == result["verification_sha256"] || error("Saved baseline verification changed: $id")
        before = JSON.parsefile(verification_path)
        choice = only(JSON.parsefile(joinpath(pass, "response.json"))["choices"])
        choice["finish_reason"] == "stop" || error("Incomplete baseline response: $id")
        output = JSON.parse(choice["message"]["content"])
        after = verify_direct_impact(verifier, id, request, output)
        for check in ("primary", "additional")
            before[check]["format"] == after[check]["format"] || error("Existing Jacquard schema or quote findings changed: $id")
        end
        replayed[id] = Dict("previous" => before, "revised" => after, "request_sha256" => digest(joinpath(pass, "request.json")),
            "response_sha256" => response_sha, "previous_verification_sha256" => result["verification_sha256"])
    end
    save_json(joinpath(directory, "baseline-verifier-replay.json"), Dict("provenance" => identity,
        "baseline_run_results_sha256" => digest(summary_path), "results" => replayed))
end

function attribution_pilot()
    length(ARGS) == 5 || error("Usage: run_attribution_pilot.jl prepare|infer|replay DATA_ROOT OUTPUT_DIRECTORY gemma|qwen BASELINE_DIRECTORY")
    mode, data, directory, model, baseline = ARGS
    spec = TOML.parsefile(joinpath(REPO, PILOT))
    spec["baseline"] == PLAN || error("Unexpected baseline protocol")
    plan = TOML.parsefile(joinpath(REPO, PLAN))
    settings = plan["runtime"]
    model_plan = TOML.parsefile(joinpath(REPO, settings["model_plan"]))["models"][model]
    identity = provenance(plan, model_plan, model)
    identity["protocol"] = spec["version"]
    identity["verifier"] = spec["verifier_version"]
    for file in (PILOT, PILOT_RUNNER, spec["extraction_protocol_addition"])
        identity["files"][file] = digest(joinpath(REPO, file))
    end
    if mode == "prepare"
        prepare_pilot(data, abspath(directory), baseline, model, model_plan, plan, spec, identity)
        return
    end
    schema = JSON.parsefile(joinpath(REPO, plan["schema"]))
    verifier = pilot_verifier(plan, spec, schema)
    if mode == "infer"
        policy = TOML.parsefile(joinpath(REPO, settings["request_policy"]))["request_policy"]
        output_policy = load_output_policy_v2(joinpath(REPO, settings["output_policy"]), policy)
        infer(directory, settings, model_plan, policy, output_policy, verifier, identity)
    elseif mode == "replay"
        replay_bounds(directory, baseline, model, verifier, identity, spec)
    else
        error("Unknown pilot stage: $mode")
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && attribution_pilot()
