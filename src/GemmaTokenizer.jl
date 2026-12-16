module GemmaTokenizer
using SHA, TOML
include(joinpath(@__DIR__, "GemmaTokenCounter.jl"))
using .GemmaTokenCounter
export token_counter
function token_counter(root,manifest_path)
    source=TOML.parsefile(manifest_path); files=Dict{String,String}()
    for file in source["files"]
        path=joinpath(root,file["path"])
        filesize(path)==file["bytes"] && bytes2hex(open(sha256,path))==file["sha256"] || error("Pinned Gemma tokenizer artifact changed")
        files[file["name"]]=path
    end
    counter=load_gemma_counter(root,manifest_path)
    sentinel="<document>\n  sentinel \n</document>"
    expected="<bos><|turn>system\nPROTOCOL<turn|>\n<|turn>user\n"*sentinel*"<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
    render_gemma_request_text([Dict("role"=>"system","content"=>"PROTOCOL"),Dict("role"=>"user","content"=>sentinel)])==expected || error("Gemma canonical framing changed")
    messages->count_gemma_request(counter,messages)
end
end
