#!/usr/bin/env julia
# Development-only capacity profiling with the pinned Julia token counter.
using Dates, Downloads, JSON3, SHA, TOML
length(ARGS) == 1 || error("Usage: julia --project=. scripts/profile_context.jl DATA_ROOT")
include(joinpath(@__DIR__, "..", "src", "ExtractionContract.jl"))
include(joinpath(@__DIR__, "..", "src", "GemmaTokenCounter.jl"))
using .ExtractionContract, .GemmaTokenCounter

const REPO = normpath(joinpath(@__DIR__, ".."))
digest(path) = bytes2hex(open(sha256, path))
text_digest(text) = bytes2hex(sha256(text))
function write_toml(path, data)
    mkpath(dirname(path))
    open(path, "w") do io
        TOML.print(io, data; sorted=true)
    end
end
function checked_file(root, file)
    path = joinpath(root, file["path"])
    filesize(path) == file["bytes"] || error("Size mismatch: $path")
    digest(path) == file["sha256"] || error("SHA-256 mismatch: $path")
    path
end

function fetch_tokenizer(root, plan)
    manifest_path = joinpath(REPO, plan["source_manifest"])
    specification = plan["tokenizer"]
    if isfile(manifest_path)
        manifest = TOML.parsefile(manifest_path)
        manifest["model"] == specification["model"] || error("Tokenizer model changed")
        manifest["revision"] == specification["revision"] || error("Tokenizer revision changed")
        return Dict(file["name"]=>checked_file(root, file) for file in manifest["files"])
    end
    directory = joinpath("models", "gemma-4-31B-it", "tokenizer", specification["revision"])
    mkpath(joinpath(root, directory))
    files = Dict{String,Any}[]
    for name in specification["files"]
        relative = joinpath(directory, name)
        path = joinpath(root, relative)
        url = "https://huggingface.co/$(specification["model"])/resolve/$(specification["revision"])/$name"
        # Downloads are staged beside the target; a failed download is never
        # mistaken for a complete artifact on the next attempt.
        temporary = path * ".partial"
        try
            Downloads.download(url, temporary)
            mv(temporary, path; force=true)
        finally
            isfile(temporary) && rm(temporary)
        end
        push!(files, Dict("name"=>name, "path"=>relative, "url"=>url,
                         "bytes"=>filesize(path), "sha256"=>digest(path)))
        println("Downloaded tokenizer artifact: $name ($(filesize(path)) bytes)")
        flush(stdout)
    end
    manifest = Dict("model"=>specification["model"], "revision"=>specification["revision"],
                    "snapshot_date"=>specification["snapshot_date"],
                    "downloaded_at_utc"=>string(now(UTC)), "files"=>files,
                    "model_weights_downloaded"=>false)
    write_toml(manifest_path, manifest)
    Dict(file["name"]=>joinpath(root, file["path"]) for file in files)
end

function quantiles(values)
    ordered = sort(values)
    Dict(label=>ordered[max(1, cld(percent * length(ordered), 100))]
         for (label, percent) in (("minimum",0), ("p50",50), ("p90",90),
                                  ("p95",95), ("p99",99), ("maximum",100)))
end

function main(args)
    length(args) == 1 || error("Usage: julia --project=. scripts/profile_context.jl DATA_ROOT")
    root = realpath(args[1])
    config_path = joinpath(REPO, "config/context-preflight-v1.toml")
    plan = TOML.parsefile(config_path)
    plan["partition"] == "development" || error("This preflight only inspects development documents")
    plan["documents_per_request"] == 1 && plan["conversation_history"] == "none" ||
        error("Each document must be an independent request")
    !plan["enable_thinking"] && !plan["add_special_tokens"] || error("Unexpected tokenization mode")
    contract = load_contract(joinpath(REPO, plan["extraction_config"]))
    preparation = TOML.parsefile(joinpath(REPO, plan["preparation_config"]))
    preparation_manifest_path = joinpath(REPO, preparation["manifest_path"])
    preparation_manifest = TOML.parsefile(preparation_manifest_path)
    tokenizer_files = fetch_tokenizer(root, plan)

    plan["add_generation_prompt"] || error("The Julia counter requires a generation prompt")
    counter = load_gemma_counter(root, joinpath(REPO, plan["source_manifest"]))
    render(messages) = render_gemma_request_text(messages)
    count_tokens(text) = count_gemma_text(counter, text)

    # Check canonical role framing, a single BOS, an open generation turn and
    # disabled thinking against an independently written small expected string.
    sentinel = "<document>\n  sentinel \n</document>"
    actual = render([Dict("role"=>"system", "content"=>"SYSTEM"), Dict("role"=>"user", "content"=>sentinel)])
    expected = "<bos><|turn>system\nSYSTEM<turn|>\n<|turn>user\n" * sentinel *
               "<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
    actual == expected || error("Official chat-template rendering differs from the expected plain-text protocol")
    count_tokens("<bos>") == 1 || error("Special token handling is not configured correctly")

    rows = Dict{String,Any}[]
    input_files = Dict{String,Any}[]
    for genre in plan["genres"]
        relative = joinpath(preparation["output_directory"], plan["partition"], genre * "-inputs.jsonl")
        file = only(filter(file->file["path"] == relative, preparation_manifest["derived_files"]))
        path = checked_file(root, file)
        push!(input_files, Dict("path"=>relative, "bytes"=>filesize(path), "sha256"=>digest(path)))
        for line in eachline(path)
            input = JSON3.read(line)
            Set(String.(keys(input))) == Set(["document_id", "genre", "text"]) || error("Unexpected input metadata")
            input["genre"] == plan["source_genres"][genre] || error("Genre mismatch")
            text = String(input["text"])
            messages = render_messages(contract, text)
            rendered = render(messages)
            # Delimiters preserve the source's leading/trailing whitespace even
            # though the canonical template trims the outside of each message.
            occursin(messages[2]["content"], rendered) || error("Document wrapper changed during rendering")
            total = count_tokens(rendered)
            required = total + plan["output_reserve_tokens"] + plan["safety_margin_tokens"]
            push!(rows, Dict("document_id"=>String(input["document_id"]), "genre"=>genre,
                "text_sha256"=>text_digest(text), "characters"=>length(text),
                "article_tokens"=>count_tokens(text), "input_tokens"=>total,
                "rendered_prompt_sha256"=>text_digest(rendered),
                "output_space_at_32k"=>plan["context_tokens"] - total - plan["safety_margin_tokens"],
                "required_with_reserved_output"=>required,
                "fits_32k_with_reserved_output"=>required <= plan["context_tokens"]))
        end
        println("Counted $genre documents: $(count(row->row["genre"] == genre, rows))")
        flush(stdout)
    end
    summary = Dict{String,Any}[]
    for genre in plan["genres"]
        subset = filter(row->row["genre"] == genre, rows)
        push!(summary, Dict("genre"=>genre, "documents"=>length(subset),
            "article_tokens"=>quantiles([row["article_tokens"] for row in subset]),
            "input_tokens"=>quantiles([row["input_tokens"] for row in subset]),
            "maximum_required_with_reserved_output"=>maximum(row["required_with_reserved_output"] for row in subset),
            "minimum_output_space_at_32k"=>minimum(row["output_space_at_32k"] for row in subset),
            "contexts"=>[Dict("tokens"=>context, "fitting_documents"=>count(row->row["required_with_reserved_output"] <= context, subset),
                              "overflow_documents"=>count(row->row["required_with_reserved_output"] > context, subset))
                         for context in plan["candidate_context_tokens"]]))
    end
    relative = joinpath(plan["output_directory"], "development-token-counts.jsonl")
    output_path = joinpath(root, relative)
    mkpath(dirname(output_path))
    open(output_path, "w") do io
        foreach(row->println(io, JSON3.write(row)), rows)
    end
    report = Dict("version"=>plan["version"], "created_at_utc"=>string(now(UTC)),
        "model_candidate"=>plan["model_candidate"], "partition"=>plan["partition"],
        "tokenizer_model"=>plan["tokenizer"]["model"], "tokenizer_revision"=>plan["tokenizer"]["revision"],
        "config_sha256"=>digest(config_path), "source_manifest_sha256"=>digest(joinpath(REPO, plan["source_manifest"])),
        "preparation_manifest_sha256"=>digest(preparation_manifest_path),
        "script_sha256"=>digest(@__FILE__), "julia_version"=>string(VERSION),
        "token_counting"=>"GemmaTokenCounter, Julia",
        "counter_sha256"=>digest(joinpath(REPO,"src/GemmaTokenCounter.jl")),
        "context_tokens"=>plan["context_tokens"], "output_reserve_tokens"=>plan["output_reserve_tokens"],
        "safety_margin_tokens"=>plan["safety_margin_tokens"], "thinking_enabled"=>false,
        "model_calls"=>0, "gpu_fit_verified"=>false, "ollama_token_counts_verified"=>false,
        "held_out_documents_read"=>0, "canonical_template_self_check"=>true,
        "truncated_or_dropped_documents"=>0, "input_files"=>input_files,
        "derived_files"=>[Dict("path"=>relative, "bytes"=>filesize(output_path), "sha256"=>digest(output_path))],
        "contract"=>contract_fingerprint(contract), "summary"=>summary,
        "limitation"=>plan["runtime_policy"])
    write_toml(joinpath(REPO, plan["result_manifest"]), report)
    println(JSON3.write(summary))
end

main(ARGS)
