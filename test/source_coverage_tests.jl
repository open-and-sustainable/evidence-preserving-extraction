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
        scan("sn00000001","1951-01-01",["another"],"Example Gazette (Springfield, Ill.)","Illinois")
        manifest=TOML.parsefile(joinpath(@__DIR__,"../data/manifests/newswire-2026-12-17.toml"))
        wire_path=joinpath(root,only(filter(f->f["year"]==1950,manifest["files"]))["path"]);mkpath(dirname(wire_path))
        wire=Dict("article"=>"fourth","dates"=>["Jan-02-1950"],"newspaper_metadata"=>[
            Dict("lccn"=>"sn00000001","newspaper_title"=>"Example Gazette","newspaper_state"=>"Illinois","newspaper_city"=>"Springfield"),
            Dict("lccn"=>"sn00000002","newspaper_title"=>"Second paper","newspaper_state"=>"California","newspaper_city"=>"Sacramento")])
        write(wire_path,JSON3.write([wire]))
        earlier=joinpath(root,only(filter(f->f["year"]==1920,manifest["files"]))["path"])
        write(earlier,JSON3.write([merge(wire,Dict("article"=>"fifth","dates"=>["Jan-01-1920"]))]))
        @test_throws ErrorException main([root,scans];output_directory=output)
        main([root,scans];output_directory=output,write_readme=false)
        totals=TOML.parsefile(joinpath(output,"totals.toml"))
        @test totals["text_records"]==7
        @test totals["distinct_exact_texts"]==6
        @test totals["newspaper_ids"]==3
        @test totals["observed_publication_days"]==5
        @test totals["paired_source_days"]==4
        @test totals["paired_state_days"]==3
        @test totals["paired_city_days"]==3
        @test totals["first_publication_date"]=="1920-01-01"
        @test totals["last_publication_date"]=="1951-01-01"
        @test occursin("outlets_and_dates_unpaired",read(joinpath(output,"corpora.csv"),String))
    end
end

@testset "Streamed archives and ambiguous publication places" begin
    mktempdir(joinpath(@__DIR__,"../data/local/tmp")) do directory
        folder=joinpath(directory,repeat("nested",24));mkpath(folder)
        write(joinpath(folder,"first.json"),"{\"value\":\"é\"}")
        write(joinpath(directory,"second.json"),"{\"value\":2}")
        archive=joinpath(directory,"fixture.tar.gz")
        run(`tar --format=pax --create --gzip --file=$archive --directory=$directory $(basename(folder)) second.json`)
        found=Dict{String,Any}()
        foreach_json_member(archive) do name,payload
            found[basename(name)]=JSON3.read(payload)
        end
        @test Set(keys(found))==Set(["first.json","second.json"])
        @test found["first.json"].value=="é"
        @test found["second.json"].value==2
    end
    places=Dict{String,Dict{String,String}}()
    merge_place!(places,"same",Dict("state"=>"Illinois","city"=>"Springfield"))
    merge_place!(places,"same",Dict("state"=>"Missouri","city"=>"Springfield"))
    @test places["same"]["state"]==""
end
