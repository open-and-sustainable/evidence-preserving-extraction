module ValidationTests
using Test, JSON3, SHA, TOML
include(joinpath(@__DIR__, "../src/ResultAnalysis.jl"))
const R = ResultAnalysis
const D = R.Row

const article = "Hail broke 2 windows. Wind damaged 3 roofs."
const root = joinpath(@__DIR__,"../data/local/tmp")
case(id,runs; p=1.0, other...) = D("article_id"=>id,"content"=>article,
    "inclusion_probability"=>p,"runs"=>runs, (String(k)=>v for (k,v) in other)...)
call(name,status; level=0,other...) = D("condition"=>name,"level"=>level,"status"=>status,
    (String(k)=>v for (k,v) in other)...)
claim(name,items; level=5,other...) = call(name,"claim"; level,claims=items,mentions=[],other...)
cells(cs...;level=0) = [D("condition"=>c,"level"=>level) for c in cs]
const windows = D("damage"=>"windows","amount"=>"2","cause"=>"Hail")
const roofs = D("damage"=>"roofs","amount"=>"3","cause"=>"Wind")

@testset "Evidence versus independently known relations" begin
    swapped = [merge(windows,D("cause"=>"Wind","evidence"=>D(
                   "damage"=>"Hail broke 2 windows.","amount"=>"A missing quote.","cause"=>"Wind damaged 3 roofs."))),
               merge(roofs,D("cause"=>"Hail","evidence"=>D("amount"=>"Hail broke 2 windows.")))]
    gold = claim("gold",[windows,roofs])
    a = case("id",[claim("wrong",swapped),claim("dup",[windows,windows]),
        claim("right",[roofs,windows]),call("none","empty";level=5,claims=[],mentions=[])];
        references=D("L5"=>gold))
    result = R.analyze([a])
    wrong, dup, right, negative = result.rows
    m = wrong["metrics"]
    @test m["record"] == (; tp=0,fp=2,fn=2)
    @test m["cause"].tp == 2
    @test m["linked_cause"] == (; tp=0,fp=2,fn=2,wrong_link=2)
    @test m["linked_amount"].tp == 2
    @test dup["metrics"]["record"].tp == 1
    @test dup["metrics"]["record"].fp == 1
    @test dup["metrics"]["linked_cause"].wrong_link == 0
    @test right["metrics"]["record"].tp == 2
    @test negative["metrics"]["record"].fn == 2
    @test negative["metrics"]["detection"].fn == 1
    checks = wrong["evidence"]
    @test [x.status for x in checks] == ["supported","quote_not_in_text","supported",
                                         "missing_evidence","value_not_in_quote","missing_evidence"]
    @test checks[1].occurrences[1]["byte_start"] == 0
    @test checks[5].exact
    @test R.verify_text("Été. Été.","Été","Été.").occurrences[2]["byte_start"] == 7
    @test R.outcome(wrong,"exact_record") == 0
    @test R.outcome(wrong,"exact_linked_cause") == 0
    @test R.outcome(right,"exact_place") === nothing
end

@testset "Cumulative tasks, unassessed damage, controls and failures" begin
    for level in 2:8
        item = D(k=>k for k in R.FIELDS[1:level])
        ref = claim("x",[item];level)
        r = only(R.analyze([case("a",[ref];references=D("L$level"=>ref))]).rows)
        @test r["metrics"]["record"].tp == 1
        @test last(R.FIELDS[1:level]) in keys(r["metrics"])
    end
    ref = claim("x",[D("damage"=>"roof")];level=2)
    wrong = claim("x",[D("damage"=>"roof","amount"=>"0")];level=2)
    m = only(R.analyze([case("a",[wrong]; references=D("L2"=>ref))]).rows)["metrics"]
    @test m["amount"] == (; tp=0,fp=1,fn=0)
    @test m["record"].tp == 0
    r = call("m","empty";level=1,mentions=[D("hazard"=>"Hail")])
    m = only(R.analyze([case("b",[r]; references=D("L1"=>r))]).rows)["metrics"]
    @test m["mention_hazard"].tp == m["detection"].tn == 1
    @test !haskey(m,"record")
    @test only(R.analyze([case("u",[wrong])]).report["conditions"]).scores == D()
    @test_throws ErrorException R.analyze([case("b",[r,r])])
    @test_throws ErrorException R.analyze([case("b",[r]; p=0)])
    @test_throws ErrorException R.analyze([case("b",[r]; detection_reference=true, references=D("L1"=>r))])
    bad = [claim("early",[windows];level=2),claim("blank",[]),
           call("incomplete","claim";level=1),call("wrong","empty";level=2,claims=[windows],mentions=[])]
    @test all(r->r["status"]=="invalid", R.analyze([case("i",bad)]).rows)
    noanswers = [case(string(i),[call("A",s)];detection_reference=false)
                 for (i,s) in enumerate(["overflow","missing","abstention","failure","invalid"])]
    s = only(R.analyze(noanswers).report["conditions"])
    @test s.response_rate == 0 && isnothing(s.flag_rate)
    @test s.answered == 0 && isempty(s.scores) && s.scheduled == 5
end

@testset "Inverse selection weights, paired contrasts and synchronized costs" begin
    plan = D("draws"=>99,"seed"=>3,
        "contrasts"=>[D("name"=>"AB","cells"=>cells("A","B")),
                      D("name"=>"interaction","cells"=>cells("A","B","C","D")),
                      D("name"=>"slope","cells"=>cells("B","A"),"bits_per_weight"=>[8,4]),
                      D("name"=>"missing","cells"=>cells("B","other"))])
    runs = [call("A","claim";seconds=3,load_seconds=2,gpu_samples=[[2^20,0],[0,2^20]]),
            call("B","empty";seconds=1),call("C","empty"),call("D","claim")]
    a = case("1",runs;p=0.5,detection_reference=false)
    b = case("2",[call("A","empty";seconds=6),call("B","claim"),call("C","claim"),
                  call("D","failure")];detection_reference=false)
    c = case("3",[call("A","overflow"),call("B","failure")];detection_reference=true)
    report = R.analyze([a,b,c];plan).report
    s = first(report["conditions"])
    @test s.scores["detection"]["false_positive_rate"] ≈ 2/3
    @test isnothing(s.scores["detection"]["recall"])
    @test s.flag_rate ≈ 2/3 && s.response_rate ≈ 3/4
    @test s.cost["peak_mib"].maximum == 1
    @test s.cost["seconds"].mean == 4
    @test s.cost["load_seconds"].n == 1
    flag(r,i) = only(filter(m->m.outcome=="flag",r["comparisons"][i].measures))
    @test flag(report,1).scheduled_pairs == 3 && flag(report,1).n == 2
    @test flag(report,1).estimate ≈ 100/3
    @test flag(report,1).disagreement.estimate == 100
    @test flag(report,1).ci95 == flag(R.analyze([c,b,a];plan).report,1).ci95
    @test flag(report,2).estimate == 200 && flag(report,2).n == 1
    @test flag(report,3).estimate ≈ -25/3
    @test flag(report,4).estimate === nothing
    @test_throws ErrorException R.costs(D("gpu_samples"=>[[1],[1,2]]))
    @test_throws ErrorException R.costs(D("seconds"=>-1))
    gpu(i,m) = D("index"=>i,"used_mib"=>m)
    samples = [D("gpus"=>[gpu(1,3),gpu(0,4)]),D("gpus"=>[gpu(0,2),gpu(1,4)])]
    @test R.costs(D("gpu_samples"=>samples))["peak_mib"] == 7
    @test R.costs(D("gpu_samples"=>samples))["device_peak_bytes"] == [4,4] .* 2^20
    pop!(samples[2]["gpus"])
    @test_throws ErrorException R.costs(D("gpu_samples"=>samples))
    z = claim("test",[windows];seconds=4)
    s = only(R.analyze([case("4",[z];references=D("L5"=>z))]).report["conditions"])
    @test s.cost["seconds_per_correct_record"] == 4
end

@testset "Scheduled majority and balanced orders" begin
    voters = ["A","B","C"]
    orders = R.rotations(voters)
    @test length(orders) == 30
    @test all(i->count(o->o[i]=="A",orders)==10,1:3)
    @test R.rotations(voters) == orders
    plan = D("ensembles"=>[D("members"=>voters,"level"=>5,"name"=>"ensemble")])
    a = claim("A",[windows,windows];seconds=1)
    b = claim("B",[roofs];seconds=2)
    c = call("C","failure";level=5,seconds=3)
    ensemble(runs) = last(R.analyze([case("e",runs;references=D("L5"=>a))];plan).rows)
    @test ensemble([a,b,c])["status"] == "abstention"
    yes = ensemble([a,claim("B",[windows];seconds=2),c])
    @test yes["metrics"]["record"].tp == 1
    @test length(yes["evidence"]) == 3
    @test all(e->e.status=="missing_evidence",yes["evidence"])
    supported = merge(windows,D("evidence"=>D("cause"=>article)))
    voted = ensemble([a,claim("B",[supported]),c])
    @test only(e for e in voted["evidence"] if e.field=="cause").status == "supported"
    @test yes["cost"]["seconds"] >= 6
    @test length(R.analyze([case("e",[a,b])];plan).rows) == 2
    @test R.vote(R.Answer.(["claim","empty"]),0).status == "abstention"
    @test R.vote(R.Answer.(["empty","empty","missing"]),0).status == "empty"
    @test R.vote(R.Answer.(["failure","missing","claim"]),0).status == "abstention"
end

@testset "Common subsets, balanced increments and precision eligibility" begin
    plan = D("seed"=>2,"draws"=>25,"family_panels"=>[D("members"=>["A","B","C"],"level"=>0)])
    a = case("1",[call("A","claim"),call("B","claim"),call("C","empty")];detection_reference=true)
    b = case("2",[call("A","claim";complete_article=false),call("B","empty";complete_article=true)])
    c = case("3",[call("A","claim"),call("B","empty"),call("C","empty")];detection_reference=false)
    result = R.analyze([a,b,c];plan)
    @test result.rows[4]["status"] == "invalid"
    @test first(result.report["conditions"]).complete_article.rate == 0
    family = only(result.report["family_panels"])
    @test family.articles == 2 && family.orders == 30
    point(k,name) = only(s for s in family.sizes if s.size == k && s.outcome == name)
    @test point(3,"accuracy").estimate == 100
    @test point(2,"abstention").estimate ≈ 200/3
    @test point(3,"abstention").change.estimate ≈ -200/3
    @test point(3,"seconds").estimate === nothing
    settings = [D("condition"=>m,"window"=>w,"format"=>f,"bits_per_weight"=>bits)
        for (m,w,f,bits) in [("A",16384,"Q4_K_M",4),("B",16384,"Q8_0",8),
                              ("C",32768,"Q4_K_M",4),("D",32768,"Q8_0",8),
                              ("E",16384,"Q5_K_M",5)]]
    panel = D("checkpoint"=>"gemma4:31b-it","level"=>0,"settings"=>settings,
              "verified"=>D(k=>true for k in R.CONTROLS),"outcomes"=>["flag"])
    plan = D("precision_panels"=>[panel],"draws"=>15)
    append!(a["runs"],[call("D","claim"),call("E","empty")])
    report() = only(R.analyze([a];plan).report["precision"])
    @test report().interpretation == "deployment_only"
    panel["checkpoint"] = "granite4.1:8b"
    @test report().reason == "unverified_window"
    for (s,r) in zip(settings,a["runs"])
        s["model_digest"] = r["model_digest"] = "synthetic-"*s["condition"]
        r["actual_window"] = s["window"]
        r["gpu_placement"] = "full"
    end
    @test report().interpretation == "controlled_precision"
    @test only(report().complete_panel.outcomes).common == 1
    panel["verified"]["source_weights"]=false
    @test report().interpretation == "deployment_only"
    v = report().comparisons
    @test only(only(x for x in v if x.kind=="window_interaction").measures).estimate == -100
    @test only(only(x for x in v if x.kind=="change_per_bit" && x.status=="scheduled").measures).estimate == -100
    @test count(x->x.status=="absent",v) == 3
end

@testset "Independent storm details without narratives" begin
    mktempdir(root) do repo
        raw = mkpath(joinpath(repo,"data/raw"))
        mkpath(joinpath(repo,"config"))
        write(joinpath(repo,"config/sources.toml"),"[target_period]\nfirst_year=2005\nlast_year=2005\n")
        source = joinpath(repo,"mini.csv")
        write(source,"EVENT_ID,STATE_FIPS,CZ_TYPE,CZ_FIPS,BEGIN_YEARMONTH,BEGIN_DAY,END_YEARMONTH,END_DAY,EVENT_TYPE,DAMAGE_PROPERTY,DAMAGE_CROPS\n"*
            "10,6,C,41,200501,31,200502,2,Hail,2.5K,\n"*
            "11,6,C,41,200502,2,200502,2,Hail,1M,0\n"*
            "12,6,Z,41,200502,1,200502,2,Hail,1B,0\n")
        path = joinpath(raw,"mini.csv.gz")
        run(pipeline(`gzip -c $source`,stdout=path))
        file = D("year"=>2005,"table"=>"details","path"=>basename(path),"bytes"=>filesize(path),
                 "sha256"=>bytes2hex(open(sha256,path)),"url"=>"https://example.test/mini.csv.gz")
        manifest = joinpath(repo,"data/manifest.toml")
        open(io->TOML.print(io,D("files"=>[file])),manifest,"w")
        entry = D("id"=>"noaa","manifest"=>"data/manifest.toml","files"=>1,"bytes"=>filesize(path),
                  "manifest_sha256"=>bytes2hex(open(sha256,manifest)))
        open(io->TOML.print(io,D("collections"=>[entry])),joinpath(repo,"data/sources.toml"),"w")
        storms = R.load_storms(repo)
        q = D("state_fips"=>"06","cz_type"=>"C","cz_fips"=>"041","event_type"=>"hail",
              "date"=>"2005-02-01","damage_type"=>"property","event_total_usd"=>2500)
        item = merge(windows,D("place"=>"Marin","time"=>"Feb 1","noaa"=>q))
        @test R.agreement(storms,item) == (;status="unique",candidates=["10"],amount_equal=true,normalized=q)
        @test R.agreement(storms,windows).status == "insufficient"
        q["damage_type"]="crops"
        @test isnothing(R.agreement(storms,item).amount_equal)
        q["date"]="2005-02-02"
        @test R.agreement(storms,item).status == "ambiguous"
        q["date"]="2005-02-03"
        r = claim("A",[item])
        result = R.analyze([case("i",[r]),case("i",[r];variant="control")];storms)
        @test result.report["noaa"].status == Dict("unmatched"=>1)
        @test all(x->isempty(x["metrics"]),result.rows)
        write(path,"modified")
        @test_throws ErrorException R.load_storms(repo)
    end
end

@testset "Quiet file interface and output isolation" begin
    mktempdir(root) do repo
        runs = [claim("A",[windows]),claim("B",[roofs])]
        write(joinpath(repo,"runs.jsonl"), JSON3.write(case("id",runs;references=D("L5"=>runs[1])))*"\n")
        plan = D("draws"=>10,"family_panels"=>[D("level"=>5,"members"=>["A","B"])],
            "contrasts"=>[D("name"=>"A-B","cells"=>cells("A","B";level=5))])
        write(joinpath(repo,"plan.json"), JSON3.write(plan))
        R.analyze_file("runs.jsonl","out";repo,planfile="plan.json")
        result = joinpath(repo,"results/out")
        @test length(JSON3.read(read(joinpath(result,"summary.json"),String)).conditions) == 2
        lines = readlines(joinpath(result,"checks.jsonl"))
        @test length(lines) == 2 && !any(occursin("windows",line) for line in lines)
        @test_throws ErrorException R.analyze_file("runs.jsonl","out";repo)
        @test_throws ErrorException R.analyze_file("runs.jsonl","../escape";repo)
    end
end

@testset "Tied detection scores and contradictory attributions" begin
    scored(id,t,y) = case(id,[call("A","claim";detection_score=t)];detection_reference=y)
    a,b,c = scored("1",0.9,true),scored("2",0.4,false),scored("3",0.4,true)
    curve(x) = only(R.analyze(x).report["conditions"]).detection_curve
    @test curve([a,b,c]).auc == 0.75
    @test curve([a,b,c]).points[2].precision == 1
    @test curve([a,c]).auc === nothing
    @test_throws ErrorException curve([scored("4",-0.1,true)])
    attribution(source,mode) = merge(windows,D("speaker"=>source,"certainty"=>mode))
    gold = claim("A",[attribution("mayor","denied"),attribution("owner","possible")];level=8)
    pred = claim("A",[attribution("mayor","possible"),attribution("owner","denied")];level=8)
    row = only(R.analyze([case("both",[pred];references=D("L8"=>gold))]).rows)
    @test row["metrics"]["speaker"].tp == row["metrics"]["certainty"].tp == 2
    @test row["metrics"]["attribution"].tp == 0
    @test R.outcome(row,"exact_attribution") == 0
end

@testset "Nested adjacent tasks retain their paired denominators" begin
    cases = D[]
    for (i,p) in enumerate([0.5,0.25])
        first = claim("A",[windows];level=5,inclusion_probability=0.5)
        next = claim("A",[i==1 ? roofs : windows];level=6,inclusion_probability=p)
        push!(cases,case(string(i),[first,next];references=D("L5"=>first,"L6"=>claim("A",[windows];level=6))))
    end
    report = R.analyze(cases;plan=D("draws"=>12)).report
    delta = only(m for m in only(report["comparisons"]).measures if m.outcome=="exact_record")
    @test delta.estimate ≈ -100/3
    @test delta.errors == (; persistent=0,resolved=0,introduced=1)
    @test_throws ErrorException R.analyze(cases;plan=D("draw"=>12))
end
end
