#!/usr/bin/env julia
# Synthetic deployment checks only. This script never opens a corpus input.
using Dates, Downloads, JSON3, JSONSchema, SHA, TOML
length(ARGS) in (1, 2) || error("Usage: julia --project=. scripts/test_local_setup.jl DATA_ROOT [CONFIG]")
const ROOT = realpath(ARGS[1])
const REPO = normpath(joinpath(@__DIR__, ".."))
const CONFIG_PATH = joinpath(REPO, length(ARGS) == 2 ? ARGS[2] : "config/deployment-smoke-v3.toml")
const PLAN = TOML.parsefile(CONFIG_PATH)
include(joinpath(@__DIR__,"..","src","GemmaTokenizer.jl"))
using .GemmaTokenizer
const API_DOWNLOADER = Downloads.Downloader()
# Model loading and long prompt evaluation can legitimately produce no response
# bytes for more than libcurl's default 20-second low-speed timeout. Keep the
# explicit overall request timeout, while disabling that separate idle cutoff.
API_DOWNLOADER.easy_hook = (easy, info)->Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_LOW_SPEED_TIME, get(PLAN, "http_low_speed_timeout_seconds", 0))

digest(path) = bytes2hex(open(sha256, path))
const DIRECTORY = joinpath(ROOT, PLAN["output_directory"], Dates.format(now(UTC), "yyyymmddTHHMMSS"))
mkpath(DIRECTORY)
function save_json(name, value)
    path = joinpath(DIRECTORY, name * ".json")
    open(io->JSON3.write(io, value), path, "w")
    path
end
function api(path; payload=nothing, name="api")
    input = isnothing(payload) ? nothing : IOBuffer(JSON3.write(payload))
    isnothing(payload) || save_json(name * "-request", payload)
    output = IOBuffer()
    response = Downloads.request(PLAN["base_url"] * path;
        method=isnothing(payload) ? "GET" : "POST", input,
        headers=["Content-Type"=>"application/json"], output,
        timeout=PLAN["request_timeout_seconds"], downloader=API_DOWNLOADER, throw=false)
    raw = String(take!(output))
    write(joinpath(DIRECTORY, name * "-response.json"), raw)
    if response isa Downloads.RequestError
        save_json(name * "-transport-error", Dict("url"=>response.url, "code"=>response.code, "message"=>response.message))
        throw(response)
    end
    response.status == 200 || error("HTTP $(response.status) at $path: $raw")
    value = JSON3.read(raw, Dict{String,Any})
    haskey(value, "error") && error("API error at $path: $(value["error"])")
    value
end

const SAMPLES = Dict{String,Any}[]
function sample_gpu()
    csv = read(`nvidia-smi --query-gpu=index,memory.used,memory.free,utilization.gpu --format=csv,noheader,nounits`, String)
    gpus = [Dict("index"=>parse(Int, fields[1]), "used_mib"=>parse(Int, fields[2]),
                 "free_mib"=>parse(Int, fields[3]), "utilization_percent"=>parse(Int, fields[4]))
            for fields in (strip.(split(line, ',')) for line in split(strip(csv), '\n'))]
    sample = Dict{String,Any}("at_utc"=>string(now(UTC)), "gpus"=>gpus,
                             "host_free_bytes"=>Sys.free_memory())
    push!(SAMPLES, sample)
    open(joinpath(DIRECTORY, "gpu-telemetry.jsonl"), "a") do io
        println(io, JSON3.write(sample))
    end
    sample
end

function tokenizer_renderer()
    PLAN["thinking"] && error("The pinned Julia counter requires thinking disabled")
    token_counter(ROOT,joinpath(REPO,PLAN["tokenizer_manifest"]))
end

messages(text) = [Dict("role"=>"system", "content"=>PLAN["system_prompt"]), Dict("role"=>"user", "content"=>text)]
canonical_name(name) = occursin(':', last(split(name, '/'))) ? name : name * ":latest"
function string_schema(keys)
    Dict("type"=>"object", "properties"=>Dict(key=>Dict("type"=>"string") for key in keys),
         "required"=>keys, "additionalProperties"=>false)
end

function long_payload(count_tokens)
    plan = PLAN["long_input"]
    function build(half)
        lines = [replace(plan["padding_line"], "{index}"=>string(index)) for index in 1:2half]
        replace(plan["prefix"], "{code}"=>plan["begin_code"]) * join(lines[1:half]) *
        replace(plan["middle"], "{code}"=>plan["middle_code"]) * join(lines[half+1:end]) *
        replace(plan["suffix"], "{code}"=>plan["end_code"])
    end
    low, high = 1, 4096
    count_tokens(messages(build(high))) >= plan["minimum_input_tokens"] || error("Synthetic upper bound too short")
    while low < high
        middle = (low + high) ÷ 2
        if count_tokens(messages(build(middle))) >= plan["minimum_input_tokens"]
            high = middle
        else
            low = middle + 1
        end
    end
    text = build(low)
    tokens = count_tokens(messages(text))
    tokens > 32768 || error("Long request must actually exceed 32K")
    tokens + plan["response_tokens"] + 256 <= PLAN["context_tokens"] || error("Synthetic request exceeds its declared context")
    text, tokens, 2low
end

function probe(label, text, schema, expected, count_tokens; response_tokens=PLAN["response_tokens"])
    request_messages = messages(text)
    length(request_messages) == 2 || error("Every request must start fresh")
    expected_tokens = count_tokens(request_messages)
    payload = Dict("model"=>PLAN["model"], "messages"=>request_messages,
        "stream"=>false, "temperature"=>PLAN["temperature"], "seed"=>PLAN["seed"],
        "reasoning_effort"=>get(PLAN, "reasoning_effort", "none"), "max_tokens"=>response_tokens,
        "response_format"=>Dict("type"=>"json_schema", "json_schema"=>Dict(
            "name"=>"deployment_probe", "strict"=>true, "schema"=>schema)))
    println("Starting synthetic probe: $label ($expected_tokens input tokens)")
    flush(stdout)
    started = time()
    response = api("/v1/chat/completions"; payload, name=label)
    elapsed = time() - started
    choice = only(response["choices"])
    content = try
        JSON3.read(choice["message"]["content"], Dict{String,Any})
    catch
        nothing
    end
    schema_valid = !isnothing(content) && isnothing(JSONSchema.validate(JSONSchema.Schema(schema), content))
    usage = response["usage"]
    actual_tokens = usage["prompt_tokens"]
    running = api("/api/ps"; name=label * "-running")
    loaded = only(filter(model->canonical_name(model["name"]) == canonical_name(PLAN["model"]), running["models"]))
    thinking = [get(choice["message"], key, "") for key in ("reasoning", "reasoning_content")]
    checks = Dict("schema_valid"=>schema_valid, "expected_response"=>content == expected,
        "finished_normally"=>choice["finish_reason"] == "stop",
        "thinking_disabled"=>all(value->isnothing(value) || isempty(value), thinking),
        "token_count_matches"=>abs(actual_tokens - expected_tokens) <= PLAN["token_count_tolerance"],
        "effective_context_matches"=>get(loaded, "context_length", 0) == PLAN["context_tokens"],
        "fully_gpu_loaded"=>get(loaded, "size_vram", 0) == get(loaded, "size", -1),
        "input_not_truncated"=>actual_tokens >= expected_tokens - PLAN["token_count_tolerance"])
    if label == "long-context"
        checks["input_above_32k"] = actual_tokens > 32768
    end
    result = Dict("probe"=>label, "passed"=>all(values(checks)), "checks"=>checks,
        "expected_input_tokens"=>expected_tokens, "actual_input_tokens"=>actual_tokens,
        "completion_tokens"=>usage["completion_tokens"], "wall_seconds"=>elapsed,
        "finish_reason"=>choice["finish_reason"], "running_model"=>loaded)
    save_json(label * "-checks", result)
    println(JSON3.write(result))
    flush(stdout)
    result
end

function main()
    results = Dict{String,Any}[]
    failures = String[]
    snapshot_directory = joinpath(DIRECTORY, "configuration")
    mkpath(snapshot_directory)
    for (source, name) in ((CONFIG_PATH, "deployment-smoke-config.toml"),
        (joinpath(REPO, PLAN["model_configuration"]), "Modelfile"),
        (joinpath(REPO, "config/extraction-v1.toml"), "extraction-v1.toml"),
        (joinpath(REPO, PLAN["schema_path"]), "extraction-v1.schema.json"),
        (joinpath(REPO, "Project.toml"), "Project.toml"),
        (joinpath(REPO, "Manifest.toml"), "Manifest.toml"),
        (joinpath(REPO, "src/GemmaTokenizer.jl"), "GemmaTokenizer.jl"),
        (joinpath(REPO, "src/GemmaTokenCounter.jl"), "GemmaTokenCounter.jl"),
        ((@__FILE__), "test_local_setup.jl"))
        cp(source, joinpath(snapshot_directory, name); force=true)
    end
    before = sample_gpu()
    length(before["gpus"]) == get(PLAN, "required_gpu_count", 2) ||
        error("Expected both GPUs to be visible. Recover the GPU/driver before retrying; no model request was sent.")
    for (source, name) in (("/tmp/weather-extremes-gemma-registry-manifest.json", "registry-manifest.json"),
                           ("/tmp/weather-extremes-gemma-pull.ndjson", "model-pull.ndjson"))
        isfile(source) && cp(source, joinpath(DIRECTORY, name); force=true)
    end
    version = api("/api/version"; name="server-version")
    tags = api("/api/tags"; name="installed-before")
    base = only(filter(model->model["name"] == PLAN["base_model"], tags["models"]))
    registry_path = joinpath(DIRECTORY, "registry-manifest.json")
    if isfile(registry_path)
        replace(base["digest"], "sha256:"=>"") == digest(registry_path) || error("Installed model differs from the saved registry manifest")
    end
    parameters = Dict{String,Any}()
    for line in eachline(joinpath(REPO, PLAN["model_configuration"]))
        startswith(line, "PARAMETER ") || continue
        _, key, value = split(line; limit=3)
        parameters[key] = isnothing(tryparse(Int, value)) ? parse(Float64, value) : parse(Int, value)
    end
    parameters["num_ctx"] == PLAN["context_tokens"] || error("Preset/config context mismatch")
    api("/api/create"; name="create-alias", payload=Dict("model"=>PLAN["model"],
        "from"=>PLAN["base_model"], "parameters"=>parameters, "stream"=>false))
    shown = api("/api/show"; name="model-show", payload=Dict("model"=>PLAN["model"]))
    installed = api("/api/tags"; name="installed-after")
    alias = only(filter(model->canonical_name(model["name"]) == canonical_name(PLAN["model"]), installed["models"]))
    api("/api/show"; name="base-model-show", payload=Dict("model"=>PLAN["base_model"]))
    count_tokens = tokenizer_renderer()
    mode = get(PLAN, "probe_mode", "full")
    mode in ("full", "load_only") || error("Unknown probe mode")
    probes = Any[]
    for (index, code) in enumerate(PLAN["short_codes"])
        push!(probes, ("fresh-request-$index", replace(PLAN["short_user_template"], "{code}"=>code),
                       string_schema(["probe"]), Dict("probe"=>code), PLAN["response_tokens"]))
    end
    if mode == "full"
        long_text, long_tokens, padding_lines = long_payload(count_tokens)
        save_json("long-input-construction", Dict("input_tokens"=>long_tokens, "padding_lines"=>padding_lines,
            "payload_sha256"=>bytes2hex(sha256(long_text)), "response_tokens"=>PLAN["long_input"]["response_tokens"]))
        push!(probes, ("project-response-schema", PLAN["schema_probe_prompt"],
            JSON3.read(read(joinpath(REPO, PLAN["schema_path"]), String), Dict{String,Any}),
            Dict("records"=>Any[]), PLAN["response_tokens"]))
        push!(probes, ("long-context", long_text, string_schema(["begin", "middle", "end"]),
            Dict("begin"=>PLAN["long_input"]["begin_code"], "middle"=>PLAN["long_input"]["middle_code"],
                 "end"=>PLAN["long_input"]["end_code"]), PLAN["long_input"]["response_tokens"]))
    end
    monitoring = Ref(true)
    monitor = @async while monitoring[]
        try
            sample_gpu()
        catch error
            push!(failures, "Telemetry: " * sprint(showerror, error))
        end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    try
        for (label, text, schema, expected, limit) in probes
            try
                push!(results, probe(label, text, schema, expected, count_tokens; response_tokens=limit))
            catch error
                message = sprint(showerror, error)
                push!(failures, "$label: $message")
                push!(results, Dict("probe"=>label, "passed"=>false, "error"=>message))
                println("Synthetic probe failed: $label: $message")
                flush(stdout)
                # Loading errors repeat on every request; preserve the first one
                # and finish with a diagnostic report instead of retrying it.
                break
            end
        end
    finally
        monitoring[] = false
        wait(monitor)
    end
    before_cleanup = sample_gpu()
    gpu_ids(sample) = Set(gpu["index"] for gpu in sample["gpus"])
    inventory_intact = gpu_ids(before_cleanup) == gpu_ids(before)
    final_running = api("/api/ps"; name="final-running")
    leave_loaded = get(PLAN, "leave_model_loaded", false) && inventory_intact &&
                   length(results) == length(probes) && all(result["passed"] for result in results) && isempty(failures)
    leave_loaded || api("/api/generate"; name="unload", payload=Dict("model"=>PLAN["model"], "keep_alive"=>0))
    after = sample_gpu()
    artifacts = [Dict("path"=>relpath(joinpath(directory, name), ROOT),
                      "bytes"=>filesize(joinpath(directory, name)), "sha256"=>digest(joinpath(directory, name)))
                 for (directory, _, names) in walkdir(DIRECTORY) for name in sort(names)]
    report = Dict("version"=>PLAN["version"], "at_utc"=>string(now(UTC)), "scope"=>PLAN["scope"],
        "passed"=>length(results) == length(probes) && all(result["passed"] for result in results) && isempty(failures) && inventory_intact,
        "probe_mode"=>mode, "long_context_test_run"=>mode == "full",
        "model_left_loaded"=>leave_loaded, "gpu_inventory_intact"=>inventory_intact,
        "server_version"=>version["version"], "base_model"=>base, "model_alias"=>alias,
        "source_url"=>"https://ollama.com/library/$(PLAN["base_model"])",
        "context_tokens"=>PLAN["context_tokens"], "model_parameters"=>parameters,
        "model_capabilities"=>get(shown, "capabilities", Any[]),
        "config_sha256"=>digest(CONFIG_PATH), "script_sha256"=>digest(@__FILE__),
        "model_configuration_sha256"=>digest(joinpath(REPO, PLAN["model_configuration"])),
        "schema_sha256"=>digest(joinpath(REPO, PLAN["schema_path"])),
        "julia_version"=>string(VERSION), "project_sha256"=>digest(joinpath(REPO, "Project.toml")),
        "token_counting"=>"GemmaTokenCounter, Julia",
        "counter_sha256"=>digest(joinpath(REPO,"src/GemmaTokenCounter.jl")),
        "gpu_hardware_csv"=>read(`nvidia-smi --query-gpu=index,name,memory.total,driver_version --format=csv`, String),
        "host_cpu"=>Sys.CPU_NAME, "host_cpu_threads"=>Sys.CPU_THREADS,
        "host_memory_bytes"=>Sys.total_memory(), "host_architecture"=>string(Sys.ARCH),
        "julia_manifest_sha256"=>digest(joinpath(REPO, "Manifest.toml")),
        "tokenizer_manifest_sha256"=>digest(joinpath(REPO, PLAN["tokenizer_manifest"])),
        "synthetic_model_calls"=>length(results), "corpus_model_calls"=>0,
        "corpus_documents_read"=>0, "research_prompt_sent_to_model"=>false,
        "probes"=>results, "errors"=>failures, "baseline"=>before, "final_gpu_state"=>after,
        "peak_used_mib_by_gpu"=>Dict(string(index)=>maximum(gpu["used_mib"] for sample in SAMPLES for gpu in sample["gpus"] if gpu["index"] == index)
                                     for index in (gpu["index"] for gpu in before["gpus"])),
        "final_running"=>final_running, "artifacts"=>artifacts,
        "limitation"=>"Synthetic infrastructure checks do not validate article extraction, the research prompt, field accuracy or the sufficiency of the 8192-token response allowance for real articles.")
    path = joinpath(REPO, PLAN["manifest_path"])
    open(io->TOML.print(io, report; sorted=true), path, "w")
    open(io->TOML.print(io, report; sorted=true), joinpath(DIRECTORY, "summary.toml"), "w")
    println("Synthetic deployment checks passed: $(report["passed"])")
    println("Report: $path")
    report["passed"] || exit(1)
end

abspath(PROGRAM_FILE) == (@__FILE__) && main()
