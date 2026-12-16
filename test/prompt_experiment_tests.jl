include(joinpath(@__DIR__,"..","src","PromptExperiment.jl"))
using .PromptExperiment
@testset "Prompt experiment isolates one message" begin
    request=render_request(contract,"  Entire source, unchanged.\n")
    original=deepcopy(request)
    base=render_prompt(contract); variant=base*"\nAn extra unit rule."
    revised=replace_protocol(request,base,variant)
    @test request==original
    @test revised["messages"][2]==request["messages"][2]
    @test verify_prompt_change(request,revised,base,variant)
    changed=deepcopy(revised); changed["temperature"]=0.5
    @test_throws ErrorException verify_prompt_change(request,changed,base,variant)
    changed=deepcopy(revised); changed["messages"][2]["content"]*=" dropped source"
    @test_throws ErrorException verify_prompt_change(request,changed,base,variant)
    changed=deepcopy(revised); changed["response_format"]["json_schema"]["name"]="another_name"
    @test_throws ErrorException verify_prompt_change(request,changed,base,variant)
    @test_throws ErrorException replace_protocol(request,"A different baseline",variant)
end
