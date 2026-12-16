#!/usr/bin/env julia
using Dates, Downloads, JSON, SHA, TOML
const REPO = normpath(joinpath(@__DIR__, ".."))
const PLAN = "config/direct-impact-v1.toml"
const RUNNER = "scripts/run_direct_impact.jl"
const RUNNER_BEFORE_IDLE_TIMEOUT_FIX = "b67b714f12cccb723af35153282725fe041f7f8c2f23fa99c89de93453d57b7c"
include(joinpath(REPO, "src", "DirectImpactSampling.jl"))
include(joinpath(REPO, "src", "DirectImpactVerification.jl"))
include(joinpath(REPO, "src", "OutputPolicyV2.jl"))
using .DirectImpactSampling, .DirectImpactVerification, .OutputPolicyV2

digest(path) = bytes2hex(open(sha256, path))

function save_json(path, value)
    open(path * ".tmp", "w") do io
        JSON.json(io, value)
        println(io)
    end
    mv(path * ".tmp", path; force=true)
end

function provenance(plan, model_plan, model)
    files = [PLAN, plan["schema"], plan["extraction_protocol"], plan["verification_baseline"],
        plan["preparation_manifest"], plan["archive_manifest"], plan["runtime"]["model_plan"],
        plan["runtime"]["request_policy"], plan["runtime"]["output_policy"], model_plan["modelfile"],
        model_plan["counter_module"], model_plan["tokenizer_manifest"], model_plan["counter_check_manifest"],
        "Project.toml", "Manifest.toml", "environments/jacquard/Manifest.toml", RUNNER,
        "scripts/count_direct_impact_requests.jl", "src/DirectImpactSampling.jl", "src/DirectImpactVerification.jl",
        "src/JacquardVerification.jl", "src/OutputPolicyV2.jl"]
    Dict("protocol" => plan["version"], "partition" => "development", "model_key" => model,
        "model" => model_plan["alias"], "model_digest" => model_plan["digest"], "julia_version" => string(VERSION),
        "files" => Dict(file => digest(joinpath(REPO, file)) for file in files))
end

function request_for(model, name, schema, prompt, wrapper, text, runtime, policy)
    Dict("model" => model, "messages" => [Dict("role" => "system", "content" => prompt),
            Dict("role" => "user", "content" => wrapper["prefix"] * text * wrapper["suffix"])],
        "temperature" => runtime["model_comparison"]["temperature"], "seed" => policy["seed"],
        "reasoning_effort" => policy["openai_reasoning_effort"], "stream" => false,
        "max_tokens" => policy["output_reserve_tokens"], "response_format" => Dict("type" => "json_schema",
            "json_schema" => Dict("name" => name, "strict" => true, "schema" => schema)))
end

function prepare(root, directory, plan, model_plan, model, runtime, policy, verifier, identity; sample_only)
    ispath(directory) && error("Output directory exists: $directory")
    sample = draw_direct_sample(REPO, root, plan, "development")
    println("Development sample: $(length(sample.refs.sampled)) episodes, $(length(sample.archive_members)) archive draws, $(length(sample.documents)) distinct documents")
    mkpath(dirname(directory))
    mktempdir(dirname(directory)) do working
        members = Dict("documents" => sample.documents, "episode_draws" => sample.refs.draws, "cutoffs" => sample.refs.cutoffs,
            "archive_years" => sample.annual, "episode_lag_bands" => sample.episode_lags,
            "archive_members" => sample.archive_members, "episode_members" => sample.episode_members)
        save_json(joinpath(working, "sample.json"), members)
        if !sample_only
            requests = mkpath(joinpath(working, "requests"))
            texts = load_selected_news(REPO, root, plan, sample.documents)
            raw_schema = read(joinpath(REPO, plan["schema"]), String)
            prompt = read(joinpath(REPO, plan["extraction_protocol"]), String) * "\nJSON schema\n" * raw_schema
            wrapper = verifier.baseline.config["source_text"]
            for doc in sample.documents
                id = doc["document_id"]
                request = request_for(model_plan["alias"], verifier.schema_id, verifier.contract["schema"], prompt,
                    wrapper, texts[id], runtime, policy)
                save_json(joinpath(requests, "$id.json"), request)
            end
            counter = joinpath(REPO, "scripts", "count_direct_impact_requests.jl")
            tokenizer = joinpath(REPO, model_plan["tokenizer_manifest"])
            counter_command = `$(Base.julia_cmd()) --startup-file=no --project=$REPO $counter $root $model $tokenizer $requests`
            counts = Dict(row["document_id"] => row["tokens"] for row in JSON.parse.(split(chomp(read(counter_command, String)), '\n')))
            Set(keys(counts)) == Set(d["document_id"] for d in sample.documents) || error("Token counts do not cover sampled articles")
            buckets = Dict{String,Dict{String,Set{String}}}()
            for link in sample.episode_members
                document = get!(Dict{String,Set{String}}, buckets, link["canonical_id"])
                for (field, bin) in sample.refs.row_bins[link["event_id"]]
                    push!(get!(Set{String}, document, field), bin)
                end
            end
            entries = [Dict("document_id" => id, "tokens" => counts[id], "request_sha256" => digest(joinpath(requests, "$id.json")),
                "magnitude_buckets" => Dict(f => sort!(collect(b)) for (f,b) in get(buckets, id, Dict())))
                for id in (d["document_id"] for d in sample.documents)]
            save_json(joinpath(working, "requests.json"), entries)
            identity["requests_sha256"] = digest(joinpath(working, "requests.json"))
        end
        identity["sample_sha256"] = digest(joinpath(working, "sample.json"))
        identity["stage"] = sample_only ? "sampled" : "prepared"
        identity["prepared_at_utc"] = string(now(UTC))
        save_json(joinpath(working, "manifest.json"), identity)
        mv(working, directory)
    end
end

function api(settings, endpoint, timeout; downloader, request=nothing, response_path=nothing)
    io = IOBuffer()
    kwargs = request === nothing ? (;) : (; method="POST", headers=["Content-Type" => "application/json"],
        input=IOBuffer(JSON.json(request)))
    result = Downloads.request(settings["base_url"] * endpoint; kwargs..., output=io, timeout, downloader, throw=false)
    raw = String(take!(io))
    response_path === nothing || write(response_path, raw)
    result isa Downloads.RequestError && throw(result)
    result.status == 200 || error("$endpoint returned HTTP $(result.status)")
    JSON.parse(raw)
end

function verify_preparation(saved, expected)
    all(k -> saved[k] == expected[k], setdiff(keys(expected), ["files"])) ||
        error("Preparation differs from the running protocol")
    prepared_files = deepcopy(saved["files"])
    # This runner revision only changes inference transport and leaves preparation compatible.
    if get(prepared_files, RUNNER, nothing) == RUNNER_BEFORE_IDLE_TIMEOUT_FIX
        prepared_files[RUNNER] = expected["files"][RUNNER]
    end
    prepared_files == expected["files"] || error("Preparation differs from the running protocol")
end

function inference_downloader()
    downloader = Downloads.Downloader()
    # Ollama can send no bytes while loading or generating a non-streaming answer.
    downloader.easy_hook = (easy, info) -> Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_LOW_SPEED_TIME, 0)
    downloader
end

function infer(directory, settings, model_plan, policy, output_policy, verifier, expected)
    manifest_path = joinpath(directory, "manifest.json")
    saved = JSON.parsefile(manifest_path)
    verify_preparation(saved, expected)
    saved["stage"] == "prepared" || error("This directory contains a sample without prepared requests")
    index_path = joinpath(directory, "requests.json")
    digest(index_path) == saved["requests_sha256"] && digest(joinpath(directory,"sample.json")) == saved["sample_sha256"] || error("Prepared inputs changed")
    entries = JSON.parsefile(index_path)
    timeout = output_policy["maximum_request_seconds"]
    context = policy["planned_context_tokens"]
    downloader = inference_downloader()
    request_api(endpoint, limit; kwargs...) = api(settings, endpoint, limit; downloader, kwargs...)
    save_json(joinpath(directory, "inference-provenance.json"),
        merge(expected, Dict("prepared_manifest_sha256" => digest(manifest_path))))
    request_api("/api/version", 5; response_path=joinpath(directory, "provider-version.json"))
    advertised = only(m for m in request_api("/api/tags", 10)["models"] if m["name"] == model_plan["alias"])
    advertised["digest"] == model_plan["digest"] || error("Local model digest differs from the run configuration")
    run = mkpath(joinpath(directory, "results"))

    function one_pass(entry, cap, pass)
        id = entry["document_id"]
        path = joinpath(directory, "requests", "$id.json")
        digest(path) == entry["request_sha256"] || error("Request changed: $id")
        subdir = mkpath(joinpath(run, id, pass))
        request = JSON.parsefile(path)
        request["max_tokens"] == cap || (request = escalate_request(request, cap))
        saved_request = joinpath(subdir, "request.json")
        report_path = joinpath(subdir, "verification.json")
        meta_path = joinpath(subdir, "result.json")
        if isfile(meta_path)
            JSON.parsefile(saved_request) == request || error("Saved request differs: $id")
            meta = JSON.parsefile(meta_path)
            digest(joinpath(subdir, "response.json")) == meta["response_sha256"] || error("Changed response: $id")
            haskey(meta, "verification_sha256") && digest(report_path) != meta["verification_sha256"] && error("Changed verification: $id")
            return meta
        end
        save_json(saved_request, request)
        response_path = joinpath(subdir, "response.json")
        started = time()
        println("$pass $id, $(entry["tokens"]) input tokens, $cap output tokens")
        flush(stdout)
        response = request_api("/v1/chat/completions", timeout; request, response_path)
        elapsed = time() - started
        loaded = only(m for m in request_api("/api/ps", 10; response_path=joinpath(subdir,"running.json"))["models"] if m["name"] == model_plan["alias"])
        loaded["digest"] == model_plan["digest"] && loaded["context_length"] == context && loaded["size_vram"] == loaded["size"] ||
            error("Model digest, effective context or GPU placement differs: $id")
        usage = response["usage"]
        usage["prompt_tokens"] == entry["tokens"] || error("Unexpected prompt token count: $id")
        choice = only(response["choices"])
        message = choice["message"]
        all(k -> get(message, k, nothing) in (nothing, ""), ("reasoning", "reasoning_content")) || error("Unexpected reasoning output: $id")
        finish = choice["finish_reason"]
        finish in ("stop", "length") || error("Unexpected finish status: $id")
        result = Dict{String,Any}("document_id" => id, "usage" => usage, "wall_seconds" => elapsed, "max_tokens" => cap,
            "finish_reason" => finish, "response_sha256" => digest(response_path), "status" => "output_cut_off")
        if finish == "stop"
            output = try
                JSON.parse(something(get(message, "content", nothing), ""))
            catch err
                err isa ArgumentError || rethrow()
                nothing
            end
            verification = verify_direct_impact(verifier, id, request, output)
            save_json(report_path, verification)
            result["status"] = verification["status"]
            result["verification_sha256"] = digest(report_path)
        end
        save_json(meta_path, result)
        result
    end

    eligible = [entry for entry in entries if admitted(output_policy, policy, context, entry["tokens"])]
    ids = Set(e["document_id"] for e in eligible)
    results = Dict(e["document_id"] => Dict("status" => "input_exceeds_context", "tokens" => e["tokens"],
        "magnitude_buckets" => e["magnitude_buckets"]) for e in entries if !(e["document_id"] in ids))
    first_pass = [one_pass(e, output_policy["base_output_tokens"], "first-pass") for e in eligible]
    rate = seconds_per_output_token(first_pass)
    for (entry, result) in zip(eligible, first_pass)
        if result["finish_reason"] == "length" && rate !== nothing
            cap, _ = escalation_cap(output_policy, policy, context, entry["tokens"], rate)
            cap <= result["max_tokens"] || (result = one_pass(entry, cap, "escalation"))
        end
        result["magnitude_buckets"] = entry["magnitude_buckets"]
        results[entry["document_id"]] = result
    end
    save_json(joinpath(directory, "run-results.json"), results)
end

function main()
    length(ARGS) == 4 || error("Usage: run_direct_impact.jl sample|prepare|infer DATA_ROOT OUTPUT_DIRECTORY gemma|qwen")
    mode, data, output, model = ARGS
    mode in ("sample", "prepare", "infer") || error("Unknown stage: $mode")
    root, directory = realpath(data), abspath(output)
    plan = TOML.parsefile(joinpath(REPO, PLAN))
    settings = plan["runtime"]
    model_plan = TOML.parsefile(joinpath(REPO, settings["model_plan"]))["models"][model]
    runtime = TOML.parsefile(joinpath(REPO, settings["request_policy"]))
    policy = runtime["request_policy"]
    output_policy = load_output_policy_v2(joinpath(REPO, settings["output_policy"]), policy)
    schema = JSON.parsefile(joinpath(REPO, plan["schema"]))
    verifier = direct_verifier(REPO, plan, schema)
    identity = provenance(plan, model_plan, model)
    if mode == "infer"
        infer(directory, settings, model_plan, policy, output_policy, verifier, identity)
    else
        prepare(root, directory, plan, model_plan, model, runtime, policy, verifier, identity; sample_only=mode == "sample")
    end
end

abspath(PROGRAM_FILE) == (@__FILE__) && main()
