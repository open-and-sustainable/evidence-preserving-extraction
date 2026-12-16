#!/usr/bin/env julia
using Dates, JSON3, JSONSchema, TOML
include(joinpath(@__DIR__,"..","src","LocalModelDiagnostics.jl"))
include(joinpath(@__DIR__,"..","src","QwenTokenizer.jl"))
using .LocalModelDiagnostics, .QwenTokenizer
length(ARGS) in (1,2) || error("Usage: julia --project=. scripts/check_qwen_runtime.jl DATA_ROOT [CONFIG]")
const REPO=normpath(joinpath(@__DIR__,".."))
const ROOT=realpath(first(ARGS))
const CONFIG=length(ARGS)==2 ? ARGS[2] : "config/qwen-comparison-v1.toml"
const PLAN=TOML.parsefile(joinpath(REPO,CONFIG))
isfile(joinpath(REPO,PLAN["runtime_manifest"])) && error("Runtime attempt already recorded; use a new version for another attempt")
function main()
    directory=joinpath(ROOT,PLAN["output_directory"],"runtime",Dates.format(now(UTC),"yyyymmddTHHMMSS"))
    store=RunStore(ROOT,directory,PLAN["native_base_url"];timeout=PLAN["timeout_seconds"])
    snapshot=joinpath(directory,"configuration"); mkpath(snapshot)
    for path in [CONFIG,PLAN["model_configuration"],PLAN["tokenizer_manifest"],"src/LocalModelDiagnostics.jl","src/QwenTokenizer.jl","scripts/check_qwen_runtime.jl"]
        cp(joinpath(REPO,path),joinpath(snapshot,basename(path)))
    end
    count_tokens=token_counter(ROOT,joinpath(REPO,PLAN["tokenizer_manifest"]))
    initial=sample_gpu(store); length(initial["gpus"])==PLAN["required_gpu_count"] || error("Both GPUs must be healthy before inference")
    version=api(store,"/api/version","server-version")
    tags=api(store,"/api/tags","installed-before")
    base=only(filter(x->canonical(x["name"])==canonical(PLAN["base_model"]),tags["models"]))
    base["digest"]==PLAN["base_model_digest"] || error("Base model digest changed")
    parameters=Dict{String,Any}()
    for line in eachline(joinpath(REPO,PLAN["model_configuration"]))
        startswith(line,"PARAMETER ") || continue
        _,key,value=split(line;limit=3)
        parameters[key]=isnothing(tryparse(Int,value)) ? parse(Float64,value) : parse(Int,value)
    end
    parameters["num_ctx"]==PLAN["context_tokens"] || error("Context recipe/config differ")
    api(store,"/api/create","create-alias";payload=Dict("model"=>PLAN["model"],"from"=>PLAN["base_model"],"parameters"=>parameters,"stream"=>false))
    api(store,"/api/show","alias-show";payload=Dict("model"=>PLAN["model"]))
    installed=api(store,"/api/tags","installed-after")
    alias=only(filter(x->canonical(x["name"])==canonical(PLAN["model"]),installed["models"]))
    messages=[Dict("role"=>"system","content"=>"Synthetic deployment check. Copy only the requested code into the declared JSON field."),Dict("role"=>"user","content"=>"Return {\"probe\":\"QWEN-SETUP-7B42\"}.")]
    schema=Dict("type"=>"object","properties"=>Dict("probe"=>Dict("type"=>"string")),"required"=>["probe"],"additionalProperties"=>false)
    request=Dict("model"=>PLAN["model"],"messages"=>messages,"temperature"=>PLAN["temperature"],"seed"=>PLAN["seed"],
        "reasoning_effort"=>PLAN["reasoning_effort"],"max_tokens"=>128,"stream"=>false,
        "response_format"=>Dict("type"=>"json_schema","json_schema"=>Dict("name"=>"qwen_runtime_check","strict"=>true,"schema"=>schema)))
    save_json(store,"probe-preview",request)
    expected_tokens=count_tokens(messages)
    started=now(UTC); errors=String[]; checks=Dict{String,Bool}(); usage=Dict{String,Any}()
    monitoring=Ref(true); healthy=Ref(true)
    monitor=@async while monitoring[]
        try healthy[] &= gpu_ids(sample_gpu(store))==gpu_ids(initial)
        catch error; healthy[]=false; push!(errors,"GPU telemetry: "*sprint(showerror,error)) end
        sleep(PLAN["telemetry_interval_seconds"])
    end
    println("Starting one short Qwen runtime probe: $expected_tokens offline input tokens"); flush(stdout)
    wall=time()
    try
        response=api(store,"/v1/chat/completions","probe";payload=request)
        choice=only(response["choices"]); message=choice["message"]
        content=try JSON3.read(message["content"],Dict{String,Any}) catch; nothing end
        usage=response["usage"]
        running=api(store,"/api/ps","running")
        loaded=only(filter(x->canonical(x["name"])==canonical(PLAN["model"]),running["models"]))
        reasoning=[get(message,key,"") for key in ("reasoning","reasoning_content")]
        checks=Dict("expected_json"=>content==Dict("probe"=>"QWEN-SETUP-7B42"),"finished_normally"=>choice["finish_reason"]=="stop",
            "thinking_disabled"=>all(x->isnothing(x)||isempty(x),reasoning),
            "context_matches"=>loaded["context_length"]==PLAN["context_tokens"],"fully_gpu_loaded"=>loaded["size_vram"]==loaded["size"],
            "token_counts_consistent"=>abs(usage["prompt_tokens"]-expected_tokens)<=PLAN["token_count_tolerance"])
        save_json(store,"probe-checks",checks)
    catch error
        push!(errors,sprint(showerror,error))
    finally
        monitoring[]=false; wait(monitor)
    end
    elapsed=time()-wall
    try api(store,"/api/generate","unload";payload=Dict("model"=>PLAN["model"],"keep_alive"=>0))
    catch error; push!(errors,"Unload: "*sprint(showerror,error)) end
    final=sample_gpu(store); intact=gpu_ids(final)==gpu_ids(initial) && healthy[]
    passed=!isempty(checks) && all(values(checks)) && isempty(errors) && intact
    passed || capture_logs(store,started)
    report=Dict("version"=>get(PLAN,"runtime_version",replace(PLAN["version"],"comparison"=>"runtime")),"passed"=>passed,"at_utc"=>string(now(UTC)),"checks"=>checks,"errors"=>errors,
        "model_alias"=>alias,"base_model"=>base,"server_version"=>version["version"],"model_parameters"=>parameters,
        "expected_input_tokens"=>expected_tokens,"usage"=>usage,"wall_seconds"=>elapsed,"gpu_inventory_intact"=>intact,
        "config_sha256"=>digest(joinpath(REPO,CONFIG)),"tokenizer_manifest_sha256"=>digest(joinpath(REPO,PLAN["tokenizer_manifest"])),
        "synthetic_model_calls"=>1,"corpus_model_calls"=>0,"long_input_test_run"=>false,"artifacts"=>artifact_index(store))
    open(io->TOML.print(io,report;sorted=true),joinpath(REPO,PLAN["runtime_manifest"]),"w")
    open(io->TOML.print(io,report;sorted=true),joinpath(directory,"summary.toml"),"w")
    println(JSON3.write(Dict("passed"=>passed,"checks"=>checks,"errors"=>errors,"manifest"=>PLAN["runtime_manifest"])))
end
main()
