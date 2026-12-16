#!/usr/bin/env julia
using Dates, DuckDB, SHA, Tables, TOML

function main(args)
    isempty(args) || error("Usage: julia --project=. scripts/inspect_latimes_metadata.jl")
    repo = normpath(joinpath(@__DIR__, ".."))
    config = TOML.parsefile(joinpath(repo, "config", "sources.toml"))
    dataset = config["news"]["dataset"]
    revision = config["news"]["revision"]
    con = DuckDB.connect(DuckDB.DB())
    entries = Any[]
    mktempdir() do directory
        for i in 0:12
            name = "train-" * lpad(i, 5, '0') * "-of-00013.parquet"
            url = "https://huggingface.co/datasets/$dataset/resolve/$revision/data/$name"
            tail = joinpath(directory, "tail.bin")
            footer = joinpath(directory, "footer.bin")
            metadata = joinpath(directory, "metadata.parquet")
            run(`curl -fsSL --retry 3 --range -8 --max-filesize 16 --connect-timeout 15 --max-time 45 $url -o $tail`)
            n = Int(ltoh(read(IOBuffer(read(tail)), UInt32))) + 8
            8 < n < 8_000_000 || error("Unexpected Parquet footer size: $n")
            range = "-$n"
            run(`curl -fsSL --retry 3 --range $range --max-filesize $n --connect-timeout 15 --max-time 45 $url -o $footer`)
            filesize(footer) == n || error("Truncated footer")
            # Only metadata is read from this temporary shell; column pages are not accessed.
            open(metadata, "w") do io
                write(io, "PAR1")
                write(io, read(footer))
            end
            result = only(Tables.rows(DuckDB.execute(con, "SELECT min(stats_min_value) AS first_date, max(stats_max_value) AS last_date, sum(num_values)::BIGINT AS rows, sum(stats_null_count)::BIGINT AS nulls FROM parquet_metadata('$metadata') WHERE path_in_schema = 'dateTime'")))
            push!(entries, Dict("file"=>name, "url"=>url, "rows"=>result.rows, "null_dates"=>result.nulls,
                                "minimum_date"=>replace(coalesce(result.first_date,""), ' '=>'T'),
                                "maximum_date"=>replace(coalesce(result.last_date,""), ' '=>'T'),
                                "footer_sha256"=>bytes2hex(open(sha256,footer))))
            println(name, " ", result.first_date, " — ", result.last_date, " null dates=", result.nulls)
        end
    end
    study_begin = string(config["study"]["first_year"]) * "-01-01"
    study_end = string(config["study"]["last_year"] + 1) * "-01-01"
    for (i, entry) in enumerate(entries)
        if entry["maximum_date"] >= study_begin && entry["minimum_date"] < study_end
            i-1 in config["news"]["shards"] || error("Study articles exist in an unselected shard: $(entry["file"])")
        end
    end
    report = Dict("source_revision"=>revision, "verified_at_utc"=>string(now(UTC))*"Z",
                  "inspection_script_sha256"=>bytes2hex(open(sha256,@__FILE__)),
                  "method"=>"Original Parquet dateTime row-group min/max and null counts; observed coverage, not archive completeness",
                  "undated_records"=>sum(e["null_dates"] for e in entries),
                  "undated_records_note"=>"The 164116 undated records are in shard 12 and cannot be assigned to any period; their file position does not establish their publication dates.",
                  "shards"=>entries)
    open(io -> TOML.print(io, report; sorted=true), joinpath(repo,"sources","latimes-shard-coverage.toml"), "w")
end

abspath(PROGRAM_FILE) == (@__FILE__) && main(ARGS)
