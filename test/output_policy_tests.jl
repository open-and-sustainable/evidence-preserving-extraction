include(joinpath(@__DIR__,"..","src","OutputPolicy.jl"))
using .OutputPolicy
@testset "Output cap fills the room the planned context leaves" begin
    request_policy=Dict("planned_context_tokens"=>49152,"output_reserve_tokens"=>8192,"safety_margin_tokens"=>256)
    policy=load_output_policy(joinpath(@__DIR__,"..","config","output-policy-v1.toml"),request_policy)
    @test output_cap(policy,request_policy,11016)==16384          # development-full input: the maximum
    @test output_cap(policy,request_policy,33678)==15218          # longest development-money input: the room left
    @test output_cap(policy,request_policy,40704)==8192           # largest admitted input keeps the frozen reserve
    @test_throws ErrorException output_cap(policy,request_policy,40705)  # admission is unchanged
    request=Dict{String,Any}("model"=>"m","messages"=>[Dict("role"=>"system","content"=>"p")],"max_tokens"=>8192,"temperature"=>0)
    revised=apply_output_policy(request,policy,request_policy,11016)
    @test revised["max_tokens"]==16384 && request["max_tokens"]==8192
    @test delete!(copy(revised),"max_tokens")==delete!(copy(request),"max_tokens")
    @test_throws ErrorException apply_output_policy(revised,policy,request_policy,11016)  # only from the frozen reserve
    @test_throws ErrorException load_output_policy(joinpath(@__DIR__,"..","config","output-policy-v1.toml"),merge(request_policy,Dict("output_reserve_tokens"=>4096)))
end
