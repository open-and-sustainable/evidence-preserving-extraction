include(joinpath(@__DIR__,"..","src","OutputPolicyV2.jl"))
using .OutputPolicyV2
@testset "Output size follows the machine; what does not fit is listed" begin
    rp=Dict("planned_context_tokens"=>49152,"output_reserve_tokens"=>8192,"safety_margin_tokens"=>256)
    policy=load_output_policy_v2(joinpath(@__DIR__,"..","config","output-policy-v2.toml"),rp)
    # Admission is the frozen rule.
    @test admitted(policy,rp,49152,40704) && !admitted(policy,rp,49152,40705)
    @test admitted(policy,rp,65536,40705)                      # a larger served context admits more
    # Rate: slowest answer that ran to its cap; answers that stopped do not count.
    results=[Dict("finish_reason"=>"length","max_tokens"=>16384,"usage"=>Dict("completion_tokens"=>16384),"wall_seconds"=>1657.0),
             Dict("finish_reason"=>"length","max_tokens"=>16384,"usage"=>Dict("completion_tokens"=>16384),"wall_seconds"=>1663.0),
             Dict("finish_reason"=>"stop","max_tokens"=>16384,"usage"=>Dict("completion_tokens"=>3434),"wall_seconds"=>900.0)]
    rate=seconds_per_output_token(results)
    @test rate≈1663/16384
    @test isnothing(seconds_per_output_token(results[3:3]))
    # Cap: the context room or the time cap, whichever is smaller.
    @test escalation_cap(policy,rp,49152,16997,rate)==(floor(Int,3480/(rate*1.25)),"time")
    @test escalation_cap(policy,rp,49152,30000,rate)==(49152-30000-256,"context")
    # Only max_tokens changes, and only upward.
    request=Dict{String,Any}("model"=>"m","messages"=>[Dict("role"=>"system","content"=>"p")],"max_tokens"=>16384)
    @test escalate_request(request,27000)["max_tokens"]==27000 && request["max_tokens"]==16384
    @test_throws ErrorException escalate_request(request,16384)
    # Records begun in a cut-off answer.
    @test records_reached("{\"records\": [{\"place\": {\"as_written\": \"A\"}}, {\"place\" : {\"as_written\": \"B\"")==2
    # Resource requests carry what is needed and the magnitude buckets.
    b=Dict("deaths_total"=>["zero"],"damage_property_usd_cents"=>["positive_decile_07","positive_decile_09"])
    e=resource_request("output_exceeds_time_budget";model="qwen",document_id="d",source="s",served_context=49152,input_token_bound=16997,
        buckets=b,native_prompt_tokens=7343,max_tokens=27000,completion_tokens=27000,records=50,seconds_per_output_token=0.1,request_policy=rp)
    @test e["seconds_needed_at_context_room"]==ceil(Int,(49152-16997-256)*0.1) && e["records_reached"]==50
    c=magnitude_counts([e])
    @test length(c)==3 && all(x->x["requests"]==1,c)
    @test_throws ErrorException load_output_policy_v2(joinpath(@__DIR__,"..","config","output-policy-v2.toml"),merge(rp,Dict("output_reserve_tokens"=>4096)))
end
