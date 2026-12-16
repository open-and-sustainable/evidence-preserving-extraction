module QwenTokenizer
using SHA, TOML
include(joinpath(@__DIR__, "QwenTokenCounter.jl"))
using .QwenTokenCounter
export token_counter
function token_counter(root,manifest_path)
    source=TOML.parsefile(manifest_path)
    files=Dict{String,String}()
    for file in source["files"]
        path=joinpath(root,file["path"])
        filesize(path)==file["bytes"] && bytes2hex(open(sha256,path))==file["sha256"] || error("Pinned tokenizer artifact changed")
        files[file["name"]]=path
    end
    counter=load_qwen_counter(root,manifest_path)
    sentinel="<document>\n  sentinel \n</document>"
    expected="<|im_start|>system\nPROTOCOL<|im_end|>\n<|im_start|>user\n"*sentinel*"<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
    render_request_text([Dict("role"=>"system","content"=>"PROTOCOL"),Dict("role"=>"user","content"=>sentinel)])==expected || error("Qwen canonical framing or thinking-disable rendering changed")
    messages->count_request(counter,messages)
end
end
