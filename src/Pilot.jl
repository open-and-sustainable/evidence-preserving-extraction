module Pilot

using CSV, Dates, Downloads, JSON3, Random, SHA, Sockets, Statistics
include("NewsCleaning.jl")
using .NewsCleaning.SourceRetrieval: destination, digest
include("LocalModelDiagnostics.jl")
using .LocalModelDiagnostics: RunStore, api, sample_gpu
include("ResultAnalysis.jl")
using .ResultAnalysis: Row
const REPO = dirname(@__DIR__)

include("PilotSampling.jl")
include("PilotSchedule.jl")
include("PilotPrompts.jl")
include("PilotRunner.jl")
include("ExtractionScheduler.jl")

readrow(path) = JSON3.read(read(path,String),Row)
function writejson(path,x)
    open(io->JSON3.write(io,x),path,"w")
end
function writelines(path,rows)
    open(path,"w") do io
        for r in rows
            JSON3.write(io,r)
            println(io)
        end
    end
end
const INPUTS = ("sample.jsonl","tasks.jsonl","settings.json","prompts.json","analysis.json")

function prepare(repo,name,seed,prior_file; n=4096,validate_counts=true)
    dir = destination(destination(repo,"runs"),name)
    ispath(dir) && error("Choose a new pilot name")
    prior = Set(filter(!isempty,strip.(readlines(destination(repo,prior_file)))))
    all(x->occursin(r"^[a-f0-9]{64}$",x),prior) || error("Expected one article SHA-256 per line")
    rng = Xoshiro(seed)
    settings = inventory(destination(repo,"config/pilot.csv"))
    articles, excluded = sample_news(repo,rng,prior;n,validate_counts)
    tasks = schedule(articles,settings,rng)
    if validate_counts
        length(settings)==104 && length(tasks)==44928 || error("Pilot matrix differs from protocol")
    end
    mkpath(dirname(dir))
    mktempdir(dirname(dir)) do tmp
        writelines(joinpath(tmp,"sample.jsonl"),articles)
        writelines(joinpath(tmp,"tasks.jsonl"),tasks)
        writejson(joinpath(tmp,"settings.json"),settings)
        writejson(joinpath(tmp,"prompts.json"),[prompt(l) for l in 0:8])
        writejson(joinpath(tmp,"analysis.json"),pilot_plan(settings,seed))
        hashes = Row(file=>digest(joinpath(tmp,file)) for file in INPUTS)
        writejson(joinpath(tmp,"manifest.json"),(; seed, prior=sort!(collect(prior)), excluded,
            articles=n, tasks=length(tasks), hashes, julia=string(VERSION)))
        mv(tmp,dir)
    end
    dir
end

function inputs(dir)
    m = readrow(destination(dir,"manifest.json"))
    for file in INPUTS
        digest(destination(dir,file))==m["hashes"][file] || error("Changed pilot input $file")
    end
    lines(file) = [JSON3.read(line,Row) for line in eachline(destination(dir,file))]
    array(file) = JSON3.read(read(destination(dir,file),String),Vector{Row})
    settings = Dict(s["condition"]=>s for s in array("settings.json"))
    (; articles=lines("sample.jsonl"), tasks=lines("tasks.jsonl"), settings,
       prompts=array("prompts.json"), fingerprint=digest(destination(dir,"manifest.json")))
end

function export_runs(dir, data)
    out = destination(dir,"articles.jsonl")
    isfile(out) && return
    indices = [Int[] for _ in data.articles]
    for (i,t) in enumerate(data.tasks)
        push!(indices[t["article"]],i)
    end
    mktempdir(dir) do tmp
        path = joinpath(tmp,"articles.jsonl")
        open(path,"w") do io
            for (a,idx) in zip(data.articles,indices)
                results = [finished(dir,data,i) for i in idx]
                any(isnothing,results) && error("Incomplete pilot")
                JSON3.write(io,merge(a,Row("runs"=>results)))
                println(io)
            end
        end
        mv(path,out)
    end
end

# Pilot and main draws use the same frozen task format and execution lock.
function run_extraction(repo,name; endpoints=["http://127.0.0.1:11876","http://127.0.0.1:11434"],
                        dual_gpu=true)
    dir = destination(destination(repo,"runs"),name)
    data = inputs(dir)
    isfile(destination(dir,"articles.jsonl")) && return
    # All runs share the same GPUs. Keep the per-run lock for older runners.
    with_run_lock(destination(repo,"runs/gpu.lock")) do
        with_run_lock(destination(dir,"run.lock")) do
            isfile(destination(dir,"articles.jsonl")) && return
            sessions = [RunStore(repo,mkpath(destination(dir,"server-$i")),url) for (i,url) in enumerate(endpoints)]
            transport = Live(sessions)
            if dual_gpu
                run_dual!(repo,dir,data,transport)
            else
                execute!(dir,data,transport)
            end
        end
    end
end

function with_run_lock(f,path)
    open(path,"a") do io
        ccall(:flock,Cint,(Cint,Cint),fd(io),6)==0 || error("Extraction already running")
        f()
    end
end

run_pilot(repo,name; kwargs...) = run_extraction(repo,name; kwargs...)

end
