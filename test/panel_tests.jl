module PanelTests
using Test, Random, JSON3
include(joinpath(@__DIR__,"../src/ResultAnalysis.jl"))
const R = ResultAnalysis
const D = R.Row

@testset "Explicit event normalization without outlet proxies" begin
    mktempdir(joinpath(@__DIR__,"../data/local/tmp")) do dir
        path = joinpath(dir,"annual.csv")
        write(path,"EVENT_ID,STATE,STATE_FIPS,CZ_TYPE,CZ_FIPS,CZ_NAME,BEGIN_YEARMONTH,BEGIN_DAY,END_YEARMONTH,END_DAY,EVENT_TYPE,DAMAGE_PROPERTY,DAMAGE_CROPS\n"*
            "10,CALIFORNIA,06,C,041,MARIN,201101,31,201102,02,Hail,5K,\n"*
            "11,CALIFORNIA,06,Z,041,MARIN,201102,02,201102,02,Flood,6K,\n")
        storms = R.index_details!(R.StormIndex(),path)
        claim = D("damage"=>"farm","place"=>"Marin County, CA","time"=>"Feb. 1, 2011","cause"=>"hail")
        @test R.agreement(storms,claim).status=="unique"
        @test R.agreement(storms,claim).candidates==["10"]
        claim["time"]="1 February 2011"
        @test R.agreement(storms,claim).status=="unique"
        claim["time"]="2011-02-04"
        @test R.agreement(storms,claim).status=="unmatched"
        for value in ("yesterday","February 1","2011-02-30","01/02/2011")
            claim["time"]=value
            @test R.agreement(storms,claim).status=="insufficient"
        end
        claim["time"]="2011-02-01"
        claim["place"]="Marin, California"
        @test R.agreement(storms,claim).status=="insufficient"
        claim["place"]="Marin County, California"
        claim["cause"]="bad weather"
        @test R.agreement(storms,claim).status=="insufficient"
    end
end

@testset "Cost matching keeps the article panel and format fixed" begin
    models = ["size:1","size:2","size:3","beta:1","delta:1","mu:1","omega:1"]
    panels = [D("checkpoint"=>m,"level"=>0,"settings"=>[D("condition"=>m,"window"=>16384,
                     "format"=>"Q4_K_M")],"outcomes"=>["flag"]) for m in models]
    plan = D("draws"=>12,"precision_panels"=>panels,"cost_matching"=>true)
    times = [1.,2.,3.,2.,2.,2.,6.1]
    articles = [D("article_id"=>string(i),"content"=>"Wind","inclusion_probability"=>0.5,
        "runs"=>[D("condition"=>m,"level"=>0,"status"=>"empty","seconds"=>v)
                 for (m,v) in zip(models,times)]) for i in 1:3]
    r = R.analyze(articles;plan)
    matched = r.report["cost_matches"]
    @test length(matched)==2
    @test all(x->x.status=="matched" && x.n==3,matched)
    @test first(matched).members==["beta:1","delta:1","mu:1"]
    @test last(matched).members==["omega:1"]
    @test all(c->first(c.measures).n==3,r.report["comparisons"])
    @test length(r.rows)==30
    articles[1]["runs"][4]["status"]="failure"
    m = R.analyze(articles;plan).report["cost_matches"]
    @test first(m).status=="outside_tolerance"
    @test first(m).gap > 0.1
    articles[1]["runs"][1]["status"]="overflow"
    @test only(R.analyze(articles;plan).report["cost_matches"]).status=="incomplete"
end

@testset "Quadrature scores, known trends and conservative fallback" begin
    rng = Xoshiro(42)
    x = [-1.,0.,1.,2.,4.]
    X = hcat(ones(5),x,x.^2)
    n = 1600
    offsets = 0.7randn(rng,n)
    w = fill(1/n,n)
    for gamma in (false,true)
        beta = [0.2,0.6,-0.1]
        eta = X*beta
        y = [gamma ? exp(eta[j]+offsets[i])*sum(randexp(rng,5))/5 :
            Float64(rand(rng)<R.logistic(eta[j]+offsets[i])) for i in 1:n,j in 1:5]
        θ = [beta;log(0.7)]
        gamma && push!(θ,log(5.0))
        loss(a) = R.trend_likelihood(a,X,y[1:40,:],fill(1/40,40),gamma)
        _,g = loss(θ)
        for j in eachindex(θ)
            h = zeros(length(θ))
            h[j] = 1e-5
            @test isapprox(g[j],(loss(θ+h)[1]-loss(θ-h)[1])/2e-5;atol=1e-5)
        end
        fit = R.trend_fit(X,y,w,gamma)
        @test !isnothing(fit)
        if !isnothing(fit)
            @test maximum(abs.(fit.coefficients-beta))<0.18
            @test abs(fit.intercept_sd-0.7)<0.2
            gamma && @test abs(fit.shape-5)<1
        end
    end
    settings = [D("format"=>f,"window"=>win,"condition"=>"$f-$win","bits_per_weight"=>bits)
                for win in (16384,32768) for (f,bits) in zip(R.FORMATS,x.+4)]
    key(s)=("original",s["condition"],5)
    groups = Dict{R.GroupKey,R.Group}()
    for (j,s) in enumerate(settings)
        groups[key(s)] = R.Group()
        for i in 1:64
            runtime = exp(0.5+0.2x[mod1(j,5)]+offsets[i]+(j>5 ? 0.4 : 0))*sum(randexp(rng,5))/5
            groups[key(s)][string(i)]=D("probability"=>0.1,"status"=>"claim","cost"=>D("seconds"=>runtime))
        end
    end
    trend = R.precision_trend(groups,settings,key,"seconds")
    linear = R.precision_trend(groups,settings,key,"seconds";degree=1)
    @test linear.status=="fitted" && length(linear.coefficients)==4
    @test trend.status=="fitted"
    @test trend.n==64
    if trend.status=="fitted"
        @test length(trend.coefficients)==6 && trend.windows==[16384,32768]
        @test abs(trend.coefficients[4]-0.4)<0.25
    end
    delete!(groups[key(settings[1])],"2")
    @test R.precision_trend(groups,settings,key,"flag").n==63
    @test R.precision_trend(groups,settings,key,"flag").reason=="separation_or_constant_cell"
    @test R.precision_trend(groups,settings[1:2],key,"seconds").status=="paired_only"
end
end
