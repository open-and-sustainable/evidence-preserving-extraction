using Dates, DuckDB, Tables, TOML
include(joinpath(@__DIR__,"..","src","EvaluationPreparation.jl"))
using .EvaluationPreparation

@testset "Reference parsing preserves zero, missing and unsupported values" begin
    @test parse_damage("10.00K")== (value=1000000,status="reported")
    @test parse_damage("1.5M")== (value=150000000,status="reported")
    @test parse_damage("1.25B")== (value=125000000000,status="reported")
    @test parse_damage("0.005K")== (value=500,status="reported")
    @test parse_damage(".5K")== (value=50000,status="reported")
    @test parse_damage(".22M")== (value=22000000,status="reported")
    @test parse_damage(".33B")== (value=33000000000,status="reported")
    @test parse_damage("0").value===0
    @test parse_damage("0.00K").value===0
    @test parse_damage("").status=="missing"
    @test parse_damage(nothing).value===nothing
    for raw in ("?","5X","-2K","1.001","999999999999B","K","0T")
        @test parse_damage(raw)==(value=nothing,status="unparsed")
    end
    @test parse_count("0")== (value=0,status="reported")
    @test parse_count("")== (value=nothing,status="missing")
    @test parse_count("several")== (value=nothing,status="unparsed")
end

@testset "Whole-episode temporal split" begin
    cutoff=Date("2009-01-01")
    @test local_time("200802","29","2400").value==DateTime("2008-03-01T00:00:00")
    @test local_time("200802","30","0").value===nothing
    @test local_time("200901","1","2360").status=="unparsed"
    @test local_time(nothing,"1","0").status=="missing"
    @test episode_partition([(Date("2008-11-29"),Date("2008-11-30"))],cutoff,31)=="development"
    @test episode_partition([(Date("2009-02-01"),Date("2009-02-02"))],cutoff,31)=="evaluation"
    @test episode_partition([(Date("2008-12-01"),Date("2008-12-02"))],cutoff,31)=="guard_band"
    @test episode_partition([(Date("2008-11-01"),Date("2008-11-02")),(Date("2009-02-01"),Date("2009-02-02"))],cutoff,31)=="guard_band"
    @test episode_partition([(nothing,Date("2008-11-30"))],cutoff,31)=="quarantine_invalid_date"
    @test episode_partition([(Date("2017-09-01"),Date("2017-09-04"))],cutoff,31;inspected=true)=="inspection_only"
end

@testset "Magnitude strata and reproducible episode sampling" begin
    cutoffs=positive_cutoffs([nothing,0,1,1,1,2,20])
    @test length(cutoffs)==10
    @test magnitude_bucket((value=0,status="reported"),cutoffs)=="zero"
    @test magnitude_bucket((value=nothing,status="missing_component"),cutoffs)=="missing"
    @test magnitude_bucket((value=nothing,status="unparsed"),cutoffs)=="unparsed"
    @test magnitude_bucket((value=1,status="reported"),cutoffs)=="positive_decile_01"
    @test all(==(1),positive_cutoffs([1,1,1,1]))
    rows=[Dict("episode_id"=>id,"partition"=>partition,"buckets"=>Dict("deaths_total"=>bucket)) for
        (id,partition,bucket) in [("a","development","zero"),("a","development","positive_decile_01"),
        ("b","development","zero"),("c","development","positive_decile_01"),("d","evaluation","zero")]]
    selected=select_episodes(rows,["deaths_total"],"development",1,"test-salt")
    @test selected==select_episodes(reverse(rows),["deaths_total"],"development",1,"test-salt")
    @test !("d" in selected)
    @test issubset(selected,select_episodes(rows,["deaths_total"],"development",2,"test-salt"))
    for bucket in ("zero","positive_decile_01")
        @test any(r["episode_id"] in selected for r in rows if r["partition"]=="development" && r["buckets"]["deaths_total"]==bucket)
    end
end

@testset "Retrieval hints do not invent administrative mappings" begin
    config=TOML.parsefile(joinpath(@__DIR__,"..","config/preparation-v1.toml"))["news"]
    raw=Dict("CZ_NAME"=>"LOS ANGELES COUNTY MOUNTAINS","CZ_TYPE"=>"Z","BEGIN_LOCATION"=>nothing,"END_LOCATION"=>nothing)
    hints=place_hints(raw,["LOS ANGELES","RIVERSIDE"],config)
    @test "los angeles" in hints
    @test "l a" in hints
    @test raw["CZ_TYPE"]=="Z"
    @test url_key("http://www.latimes.com/example.html#section")==url_key("https://www.latimes.com/example.html")
    @test normalized_copy_text(" A\n  B ")=="a b"
    matcher=compile_place_hints(["los angeles","los angeles county","orange"])
    @test Set(match_place_hints(matcher,["los angeles","los angeles county","orange"],"In Los Angeles County and Orange."))==Set(["los angeles","los angeles county","orange"])
    @test isempty(match_place_hints(matcher,["los angeles","los angeles county","orange"],"Orangeburg is elsewhere."))
    connection=DuckDB.connect(DuckDB.DB())
    for text in (" A\n  B ","\tZERO\r\n","\u00a0A\u00a0","A\u00a0B")
        quoted="'"*replace(text,"'"=>"''")*"'"
        result=only(Tables.rows(DuckDB.execute(connection,"SELECT trim(lower(regexp_replace($quoted,'[[:space:]]+',' ','g'))) AS value")))
        @test result.value==normalized_copy_text(text)
    end
    close(connection)
end
