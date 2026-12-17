using SHA
include(joinpath(@__DIR__, "..", "src", "SourceRetrieval.jl"))
using .SourceRetrieval

@testset "Exact source retrieval preserves snapshots and rejects changed files" begin
    temporary_root = joinpath(@__DIR__, "..", "data", "local", "tmp")
    mkpath(temporary_root)
    mktempdir(temporary_root) do root
        file = Dict("path" => "news/example/snapshot/article.bin", "url" => "https://example.test/article",
            "bytes" => 7, "sha256" => bytes2hex(sha256("example")))
        @test inspect_file(root, file)["status"] == "missing"
        calls = Ref(0)
        download = (url, path) -> (calls[] += 1; write(path, "example"))
        @test retrieve_file(root, file; download)["status"] == "downloaded_and_verified"
        @test retrieve_file(root, file; download)["status"] == "verified"
        @test calls[] == 1
        @test inspect_file(root, file; verify_sha256=false)["status"] == "size_matches_hash_unchecked"
        write(destination(root, file["path"]), "EXAMPLE")
        @test inspect_file(root, file)["status"] == "sha256_mismatch"
        @test_throws ErrorException retrieve_file(root, file; download)
        @test read(destination(root, file["path"]), String) == "EXAMPLE"
        @test calls[] == 1

        other = merge(file, Dict("path" => "news/example/snapshot/other.bin"))
        @test_throws ErrorException retrieve_file(root, other; download=(url, path) -> write(path, "changed"))
        @test !ispath(destination(root, other["path"]))
        @test readdir(dirname(destination(root, other["path"]))) == ["article.bin"]
        @test_throws ErrorException destination(root, "../escape")
        @test_throws ErrorException destination(root, "/absolute/path")
        mktempdir(temporary_root) do outside
            symlink(outside, joinpath(root, "linked"))
            @test_throws ErrorException destination(root, "linked/escape")
        end
    end
    collections = source_collections(normpath(joinpath(@__DIR__, "..")), "all")
    @test Set(collection["id"] for collection in collections) == Set(["noaa", "american_stories", "newswire"])
    @test sum(length(collection["files"]) for collection in collections) == 514
    american=only(filter(c->c["id"]=="american_stories",collections))
    wire=only(filter(c->c["id"]=="newswire",collections))
    @test length(american["files"])==180
    @test extrema(file["year"] for file in american["files"])==(1770,1964)
    @test sort([file["year"] for file in wire["files"]])==collect(1878:1977)
    @test_throws ErrorException source_collections(normpath(joinpath(@__DIR__, "..")), "unknown")
end
