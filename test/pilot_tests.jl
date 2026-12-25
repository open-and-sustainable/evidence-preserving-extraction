module PilotTests
using Test, JSON3, Random, CodecZlib
include(joinpath(@__DIR__,"../src/Pilot.jl"))
const P = Pilot
const D = P.Row
const R = P.ResultAnalysis
const tmp = joinpath(@__DIR__,"../data/local/tmp")
const catalog = joinpath(@__DIR__,"../config/pilot.csv")
const settings = P.inventory(catalog)

@testset "Frozen pilot design" begin
    @test length(settings)==104
    @test length(P.checkpoints(settings))==21
    @test length(P.families(settings))==18
    @test count(s->!isempty(s["checkpoint"]),settings)==93
    @test count(s->s["rank"]>0 && !isempty(s["checkpoint"]),settings)==7
    articles = [D("family"=>i<=256,"detailed"=>i<=64,"inclusion_probability"=>0.5) for i in 1:4096]
    jobs = P.schedule(articles,settings,Xoshiro(22))
    @test length(jobs)==44928
    @test allunique([(j.article,j.condition,j.level) for j in jobs])
    @test all(t->t.level==0 && t.probability==0.5,filter(t->t.article>256,jobs))
    @test count(t->t.article==1,jobs)==18*9+(93-7)*3
    @test count(t->t.article==65,jobs)==18*3
    @test count(t->t.article==257,jobs)==2
    @test count(t->t.position>0,jobs)==93*64*3
    granite = [t for t in jobs if t.level==5 && startswith(t.condition,"granite4.1:8b-")]
    @test [t.position for t in granite if t.article==1] == collect(1:20)
    @test all(3<=count(t->t.position==p && t.condition==first(granite).condition,granite)<=4 for p in 1:20)
    @test P.quotas([1,2,7,10],10)==[1,1,3,5]
    @test_throws ErrorException P.quotas([1,1],3)
    @test_throws ErrorException P.quotas([10,20],1)
end

function synthetic_frame(repo)
    mkpath(joinpath(repo,"config"))
    cp(catalog,joinpath(repo,"config/pilot.csv"))
    excluded = ""
    for (index,corpus) in enumerate(P.COLLECTIONS)
        folder = mkpath(joinpath(repo,"data/clean/news",corpus))
        P.NewsCleaning.compressed(joinpath(folder,"a.jsonl.gz")) do io
            for i in 1:80
                row = (; state=iseven(i) ? "CA" : "VA", date=i<=40 ? "2010-04-30" : "2020-02-02",
                       city="A",source="Test",url="$index/$i",title="Title",
                       content=repeat("Snow ",i)*"fell.")
                i==1 && index==1 && (excluded=P.article_id(corpus,row))
                println(io,JSON3.write(row))
            end
        end
    end
    write(joinpath(repo,"prior.txt"),excluded*"\n")
    excluded
end

function response(content;tokens=20,stop="stop")
    D("prompt_eval_count"=>tokens,"eval_count"=>4,"message"=>D("content"=>content),
      "done"=>true,"done_reason"=>stop,"load_duration"=>0)
end

mutable struct Fake
    count::Int
    limit::Int
end

function P.infer!(fake::Fake,s,dir,request,meta)
    fake.count==fake.limit && throw(InterruptException())
    fake.count += 1
    @assert length(request["messages"])==2
    @assert !request["truncate"] && !request["shift"]
    @assert !haskey(request,"context")
    @assert request["options"]["num_ctx"]==s["window"]
    @assert startswith(request["messages"][2]["content"],"Title\n\nSnow ")
    meta["seconds"] = 1.0
    result = D("status"=>"empty")
    meta["level"] >= 1 && (result["mentions"]=[])
    meta["level"] >= 2 && (result["claims"]=[])
    response(JSON3.write(result))
end
P.release!(fake::Fake) = nothing

@testset "Nested sampling, frozen inputs and restart without repeat calls" begin
    mktempdir(tmp) do repo
        excluded = synthetic_frame(repo)
        a,ids = P.sample_news(repo,Xoshiro(2),Set([excluded]);n=64,validate_counts=false)
        @test ids==[excluded]
        @test all(x->x["article_id"]!=excluded,a)
        @test count(x->x["family"],a)==4 && count(x->x["detailed"],a)==1
        @test all(x->!x["detailed"] || x["family"],a)
        @test length(unique((x["state"],x["date"]) for x in a))==4
        @test all(x->1<=x["quartile"]<=4,a)
        dir = P.prepare(repo,"sample",2,"prior.txt"; n=64,validate_counts=false)
        data = P.inputs(dir)
        @test data.articles==a
        # Check every configured setting and analysis on one nested set.
        full = [merge(article,D("runs"=>D[])) for article in data.articles]
        for t in data.tasks
            r = D("level"=>t["level"],"condition"=>t["condition"],"status"=>"empty",
                  "inclusion_probability"=>t["probability"],"seconds"=>1.0)
            t["level"]>=1 && (r["mentions"]=[])
            t["level"]>=2 && (r["claims"]=[])
            push!(full[t["article"]]["runs"],r)
        end
        plan = P.readrow(joinpath(dir,"analysis.json"))
        plan["draws"] = 2
        report = R.analyze(full;plan).report
        @test length(report["precision"])==63
        @test all(x->x.scheduled==1,report["pooled_precision"])
        @test all(c->c.scheduled==1,first(report["precision"]).coverage)
        @test length(report["pooled_precision"])==6
        @test length(report["family_panels"])==9
        @test length(report["cost_matches"])==72
        @test length(JSON3.write(report))>0
        @test_throws ErrorException P.prepare(repo,"sample",2,"prior.txt")
        @test_throws ErrorException P.prepare(repo,"../outside",2,"prior.txt")
        jobs = [first(t for t in data.tasks if t["level"]==level) for level in 0:8]
        data = merge(data,(;tasks=jobs))
        fake = Fake(0,4)
        @test_throws InterruptException P.execute!(dir,data,fake)
        @test !isfile(joinpath(dir,"articles.jsonl"))
        @test !isnothing(P.finished(dir,data,4)) && isnothing(P.finished(dir,data,5))
        fake.limit = 9
        P.execute!(dir,data,fake)
        P.execute!(dir,data,fake)
        @test fake.count==9
        exported = map(l->JSON3.read(l,D),readlines(joinpath(dir,"articles.jsonl")))
        @test sum(a->length(a["runs"]),exported)==9
        @test length(R.analyze(filter(a->!isempty(a["runs"]),exported)).rows)==9
        write(joinpath(dir,"sample.jsonl"),"tampered")
        @test_throws ErrorException P.inputs(dir)
    end
end

@testset "Synthetic adapter checks residency and synchronous GPU observations" begin
    mktempdir(tmp) do dir
        s=first(settings)
        server=P.RunStore(dir,dir,"http://127.0.0.1:1")
        resident = D("digest"=>s["model_digest"],"context_length"=>s["window"],
                     "size"=>1,"size_vram"=>1,"details"=>D("quantization_level"=>s["format"]))
        active=Ref(false)
        function stub(store,path,record;payload=nothing)
            if path=="/api/generate"
                active[]=payload["keep_alive"]!=0
                return D()
            elseif path=="/api/ps"
                return D("models"=>active[] ? [resident] : [])
            end
            @assert path=="/api/chat" && active[]
            sleep(0.31)
            response("""{"status":"empty"}""")
        end
        gpu(store)=D("gpus"=>[D("index"=>0,"used_mib"=>active[] ? 3 : 1)])
        live=P.Live([server],Dict(s["model_digest"]=>server),nothing,"simulated",gpu,stub)
        meta=D()
        r=P.infer!(live,s,dir,P.chat_request(s,"Text",P.prompt(0)),meta)
        @test P.decision!(meta,r,s,0)["status"]=="empty"
        @test length(meta["gpu_samples"])>=3
        @test R.costs(meta)["peak_mib"]==3
        @test meta["idle_bytes"]==[2^20]
        @test meta["runtime"]=="simulated" && meta["actual_window"]==16384
        P.release!(live)
        @test !active[]
    end
end

@testset "Response boundary and deployment checks" begin
    s=first(settings)
    for level in 0:8
        @test length(P.instructions(level))>0
        @test length(P.schema(level)["required"])==min(level+1,3)
    end
    @test !occursin("speaker",P.instructions(6))
    @test occursin("speaker",P.instructions(7))
    @test P.decision!(D(),response("{}"),s,0)["status"]=="invalid"
    @test P.decision!(D(),response("bad JSON"),s,0)["status"]=="invalid"
    @test P.decision!(D(),response("{}";tokens=8193),s,0)["status"]=="overflow"
    @test P.decision!(D(),response("{}";stop="length"),s,0)["status"]=="invalid"
    @test P.decision!(D(),response("""{"status":"claim"}""";tokens=8192),s,0)["status"]=="claim"
    @test P.decision!(D(),response("""{"status":"empty","seconds":99}"""),s,0)["status"]=="invalid"
    @test P.classify(ErrorException("out of memory"))["reason"]=="allocation"
    @test P.classify(ErrorException("prompt too long"))["status"]=="overflow"
    info=D("digest"=>s["model_digest"],"context_length"=>16384,"size"=>100,"size_vram"=>100,
           "details"=>D("quantization_level"=>s["format"]))
    @test isnothing(P.check_resident(info,s))
    for change in (D("digest"=>"other"),D("context_length"=>32768),D("size_vram"=>99),
                   D("details"=>D("quantization_level"=>"bad")))
        @test_throws ErrorException P.check_resident(merge(info,change),s)
    end
end
end
