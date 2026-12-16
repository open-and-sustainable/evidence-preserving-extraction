include(joinpath(@__DIR__,"..","src","QwenTokenCounter.jl"))
using .QwenTokenCounter
@testset "Qwen token counter framing (no tokenizer file needed)" begin
    table=QwenTokenCounter.byte_characters()
    @test length(table)==256 && length(unique(table))==256
    @test table[UInt8(' ')+1]=='Ġ' && table[UInt8('\n')+1]=='Ċ' && table[UInt8('A')+1]=='A'
    # The template trims both messages (Python str.strip), keeps inner whitespace, and disables thinking.
    messages=[Dict("role"=>"system","content"=>"PROTOCOL\n"),Dict("role"=>"user","content"=>" <document>\n  sentinel \n</document>\x1c")]
    @test render_request_text(messages)=="<|im_start|>system\nPROTOCOL<|im_end|>\n<|im_start|>user\n<document>\n  sentinel \n</document><|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
    @test_throws ErrorException render_request_text(messages[2:2])
    # A text may end in a non-ASCII character (no merges here: each UTF-8 byte is one token).
    c=QwenTokenCounter.Counter(["<|im_end|>"],r"\p{L}+|\s+|.",Dict{Tuple{String,String},Int}(),table,Dict{String,Int}())
    @test count_text(c,"é")==2 && count_text(c,"<|im_end|>é")==3 && count_text(c,"a<|im_end|>")==2
end
