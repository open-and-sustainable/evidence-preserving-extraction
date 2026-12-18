module CleaningTests
using Test, Dates, JSON3, TOML, CSV, SHA
include(joinpath(@__DIR__,"../scripts/clean_news.jl"))
using .NewsCoverage.NewsCleaning
const N = NewsCleaning
const C = NewsCoverage

@testset "Dated US articles and ambiguous locations" begin
    mkpath(LOCAL)
    mktempdir(LOCAL) do tmp
        inputs = Dict("CA"=>["CA.gz"], "NV"=>["NV.gz"])
        article = (is_news_article=true, publication_date="2005-01-01",content="text",title="headline",
                   media_name="First",location=(state="California",city="Oakland, CA"),response_code=200)
        conflict = merge(article,(media_name="Cross-border",))
        rows = [article,article,conflict,merge(article,(publication_date="2025-12-31",)),
                merge(article,(publication_date="2004-12-31",)),merge(article,(publication_date="2026-01-01",)),
                merge(article,(publication_date="2025-02-29",)),merge(article,(response_code=404,)),
                merge(article,(content="  ",)),merge(article,(is_news_article=false,))]
        for (name,items) in [("CA.gz",rows),("NV.gz",[conflict])]
            N.compressed(joinpath(tmp,name)) do io
                for row in items
                    println(io,JSON3.write(row))
                end
            end
        end
        stage = joinpath(tmp,"stage")
        base = joinpath(tmp,"clean")
        mkpath(stage)
        counts, conflicts = N.scan_partitions(tmp,stage,inputs,N.YEARS)
        N.deduplicate(stage,joinpath(base,"3dlnews2"),"3dlnews2",counts;conflicts)
        @test counts["retained"] == 2
        @test counts["duplicate_captures"] == 1
        @test counts["folder_state_disagreements"] == counts["other_copies_of_conflicting_outlets"] == 1
        @test counts["outside_period"] == 2
        @test all(counts[k] == 1 for k in ("http_error","empty_text","not_flagged","invalid_or_missing_date"))

        tsv = joinpath(tmp,"nela.tsv")
        write(tsv,"date\tstate\tcity\tsource\tcontent\tlocal_id\tkey\turl\ttitle\tauthor\tfips\tcounty\tpublished\n" *
            "2005-01-01\tCA\tOakland\tSecond\ttext\t1\tA\tu\tt\ta\t1\tc\tp\n" *
            "2005-01-02\tCA\t\tSecond\t\"multi\nline\"\t2\tB\tv\tt\ta\t1\tc\tp\n" *
            "2005-01-02\t\t\tOther\ttext\t3\tC\tw\tt\ta\t1\tc\tp\n")
        nela = mkpath(joinpath(tmp,"nela"))
        n = N.scan_nela(tsv,joinpath(nela,"local.jsonl.gz"))
        @test n["unknown_state"] == 1
        N.deduplicate(nela,joinpath(base,"media_storms"),"media_storms",n)
        result = C.scan(base)
        out = joinpath(tmp,"coverage")
        C.publish(result;out)
        stats = TOML.parsefile(joinpath(out,"downloaded_news.toml"))["combined"]
        @test stats["articles"] == 4
        @test stats["distinct_exact_texts"] == 2
        @test stats["state_days"] == 3
        @test stats["city_days"] == 2
        @test stats["articles_without_city"] == 1
        @test length(CSV.File(joinpath(out,"state_year.csv"))) == 51*21
        rm(joinpath(base,"media_storms","local.jsonl.gz"))
        @test_throws ErrorException C.scan(base)
    end
end
@testset "Prune only checksum-matched CommonsWire files" begin
    mktempdir(LOCAL) do repo
        dir = mkpath(joinpath(repo,"data/raw/news/commonswire/v0.3.0"))
        manifest = joinpath(repo,"data/manifest.toml")
        file = Dict("path"=>"news/commonswire/v0.3.0/index.csv","bytes"=>4,
                    "sha256"=>bytes2hex(sha256("test")))
        open(io -> TOML.print(io,Dict("files"=>[file])),manifest,"w")
        entry = Dict("id"=>"commonswire","enabled"=>false,"manifest"=>"data/manifest.toml",
                     "manifest_sha256"=>bytes2hex(open(sha256,manifest)))
        open(io -> TOML.print(io,Dict("collections"=>[entry])),joinpath(repo,"data/sources.toml"),"w")
        index = joinpath(dir,"index.csv")
        other = joinpath(dir,"unlisted.txt")
        write(index,"edit")
        write(other,"text")
        @test_throws ErrorException prune_commonswire(repo)
        @test read(index,String) == "edit"
        write(index,"test")
        prune_commonswire(repo)
        @test !isfile(index)
        @test read(other,String) == "text"
    end
end
end
