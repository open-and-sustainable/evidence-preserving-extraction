#!/usr/bin/env julia
using JSON3, TOML
include(joinpath(@__DIR__, "..", "src", "GemmaTokenCounter.jl"))
include(joinpath(@__DIR__, "..", "src", "QwenTokenCounter.jl"))

function main()
    root, model, manifest, directory = ARGS
    counter, count_request = if model == "gemma"
        (GemmaTokenCounter.load_gemma_counter(root, manifest), GemmaTokenCounter.count_gemma_request)
    elseif model == "qwen"
        (QwenTokenCounter.load_qwen_counter(root, manifest), QwenTokenCounter.count_request)
    else
        error("Unsupported tokenizer: $model")
    end
    for path in sort!(readdir(directory; join=true))
        request = JSON3.read(read(path, String))
        println(JSON3.write((; document_id=splitext(basename(path))[1], tokens=count_request(counter, request["messages"]))))
    end
end

main()
