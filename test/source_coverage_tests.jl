using JSON3
include(joinpath(@__DIR__,"../scripts/summarize_data.jl"))

@testset "Coverage counts observed dates and preserves unpaired metadata" begin
    mktempdir(joinpath(@__DIR__,"../data/local/tmp")) do directory
        root=joinpath(directory,"raw");scans=joinpath(directory,"scans");output=joinpath(directory,"coverage")
        mkpath(scans)
        function scan(id,date,texts,title,state)
            row=Dict("lccn"=>Dict("lccn"=>id,"title"=>title,"state"=>state),"scan"=>Dict("lccn"=>nothing),"edition"=>Dict("date"=>date),"full articles"=>[Dict("article"=>text) for text in texts])
            write(joinpath(scans,"$(date)_p1_$(id)_1_1_1.json"),JSON3.write(row))
        end
        scan("sn00000001","1950-01-01",["same","unique"],"Example Gazette (Springfield, Ill.)","Illinois")
        scan("sn00000001","1950-01-03",["same"],"Example Gazette (Springfield, Ill.)","Illinois")
        scan("sn00000003","1950-01-01",["third"],"Unlocated newspaper","")
        manifest=TOML.parsefile(joinpath(@__DIR__,"../data/manifests/newswire_1950-2026-12-17.toml"))
        wire_path=joinpath(root,only(manifest["files"])["path"]);mkpath(dirname(wire_path))
        wire=Dict("article"=>"fourth","dates"=>["Jan-02-1950"],"newspaper_metadata"=>[
            Dict("lccn"=>"sn00000001","newspaper_title"=>"Example Gazette","newspaper_state"=>"Illinois","newspaper_city"=>"Springfield"),
            Dict("lccn"=>"sn00000002","newspaper_title"=>"Second paper","newspaper_state"=>"California","newspaper_city"=>"Sacramento")])
        write(wire_path,JSON3.write([wire]))
        main([root,scans];output_directory=output,write_readme=false)
        totals=TOML.parsefile(joinpath(output,"totals.toml"))
        @test totals["text_records"]==5
        @test totals["distinct_exact_texts"]==4
        @test totals["newspaper_ids"]==3
        @test totals["observed_publication_days"]==3
        @test totals["paired_source_days"]==3
        @test totals["paired_state_days"]==2
        @test totals["paired_city_days"]==2
        @test occursin("outlets_and_dates_unpaired",read(joinpath(output,"corpora.csv"),String))
    end
end
