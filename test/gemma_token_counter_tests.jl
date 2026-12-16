include(joinpath(@__DIR__,"..","src","GemmaTokenCounter.jl"))
using .GemmaTokenCounter
@testset "Gemma token counter framing and merge order (no tokenizer file needed)" begin
    # The template trims both messages (Python str.strip), keeps inner whitespace, and disables thinking.
    messages=[Dict("role"=>"system","content"=>" PROTOCOL\n"),Dict("role"=>"user","content"=>"<document>\n  sentinel \n</document>\n")]
    @test render_gemma_request_text(messages)=="<bos><|turn>system\nPROTOCOL<turn|>\n<|turn>user\n<document>\n  sentinel \n</document><turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
    @test_throws ErrorException render_gemma_request_text(messages[2:2])
    # The heap pops the lowest rank first and, among equal ranks, the leftmost position.
    h=NTuple{3,Int}[]
    for x in [(5,1,9),(2,7,9),(2,3,9),(9,0,9)]; GemmaTokenCounter.heap_push!(h,x); end
    @test [GemmaTokenCounter.heap_pop!(h) for _ in 1:4]==[(2,3,9),(2,7,9),(5,1,9),(9,0,9)] && isempty(h)
    # Merges: lowest rank first, leftmost among equals; characters outside the vocabulary fall back to bytes.
    vocab=Dict("a"=>1,"b"=>2,"ab"=>3,"aa"=>4,"▁"=>5,"▁a"=>6)
    bytes=collect(100:355)
    c=GemmaTokenCounter.Counter(["<bos>"],vocab,Dict((1,2)=>(1,3),(1,1)=>(2,4),(5,1)=>(3,6)),bytes,Dict{String,Int}())
    @test count_gemma_text(c,"aab")==2           # a + ab: (a,b) outranks (a,a)
    @test count_gemma_text(c,"aaa")==2           # aa + a: leftmost first
    @test count_gemma_text(c,"<bos> a")==2       # <bos>, then " a" -> "▁a"
    @test count_gemma_text(c,"é")==2             # two UTF-8 bytes
end
