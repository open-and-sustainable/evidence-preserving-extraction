module NOAACleaningTests
using Test, SHA
include(joinpath(@__DIR__,"../scripts/clean_noaa.jl"))

@testset "Verify all study tables before pruning NOAA exports" begin
    mktempdir(joinpath(@__DIR__,"../data/local/tmp")) do repo
        raw = mkpath(joinpath(repo,"data/raw/snapshot"))
        mkpath(joinpath(repo,"config"))
        tables = ["details","fatalities","locations"]
        config = Dict("target_period"=>Dict("first_year"=>2005,"last_year"=>2005),
                      "noaa"=>Dict("tables"=>tables))
        open(io->TOML.print(io,config),joinpath(repo,"config/sources.toml"),"w")
        csv = joinpath(repo,"input.csv")
        write(csv,"EVENT_ID,NARRATIVE\n7,\"a\nb\"\n8,test\n")
        files = Dict[]
        for name in tables
            file = "StormEvents_$(name)-ftp_v1.0_d2005_c20260101.csv.gz"
            path = joinpath(raw,file)
            run(pipeline(`gzip -c $csv`,stdout=path))
            push!(files,Dict("path"=>"snapshot/"*file,"year"=>2005,"table"=>name,
                             "bytes"=>filesize(path),"sha256"=>bytes2hex(open(sha256,path)),
                             "url"=>"https://example.test/"*file))
        end
        manifest = joinpath(repo,"data/manifest.toml")
        open(io->TOML.print(io,Dict("files"=>files)),manifest,"w")
        entry = Dict("id"=>"noaa","manifest"=>"data/manifest.toml","files"=>3,
                     "bytes"=>sum(f->f["bytes"],files),"manifest_sha256"=>bytes2hex(open(sha256,manifest)))
        open(io->TOML.print(io,Dict("collections"=>[entry])),joinpath(repo,"data/sources.toml"),"w")
        old = joinpath(raw,"StormEvents_details-ftp_v1.0_d2004_c20260101.csv.gz")
        current = joinpath(repo,"data/raw",first(files)["path"])
        cp(current,old)
        other = joinpath(raw,"notes_2004.csv.gz")
        cp(current,other)
        rm(current)
        @test_throws ErrorException clean_noaa(repo;prune=true)
        @test isfile(old)
        cp(old,current)
        clean_noaa(repo)
        @test isfile(old)
        clean_noaa(repo;prune=true)
        @test !isfile(old) && isfile(other) && isfile(current)
        @test only(CSV.File(joinpath(repo,"data/coverage/noaa_year.csv"))).details == 2
    end
end
end
