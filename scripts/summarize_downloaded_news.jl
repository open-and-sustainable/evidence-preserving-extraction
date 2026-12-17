using CSV
using Dates
using TOML

const REPO = normpath(joinpath(@__DIR__, ".."))
const OUT = joinpath(REPO, "data", "coverage")
const FIRST_YEAR = 2005
const LAST_YEAR = 2025

function write_csv(path, header, rows)
    escape(value) = begin
        s = string(value)
        occursin(r"[,\"\r\n]", s) ? "\"" * replace(s, '"' => "\"\"") * "\"" : s
    end
    open(path, "w") do io
        println(io, join(header, ','))
        for row in rows
            println(io, join(escape.(row), ','))
        end
    end
end

function count_commonswire()
    path = joinpath(REPO, "data/raw/news/commonswire/v0.3.0/index.csv")
    isfile(path) || return (0, 0, 0)
    counts = Dict{Tuple{String,Int},Int}()
    days = Dict{Tuple{String,Int},Set{Date}}()
    all_rows = 0
    in_period = 0
    for row in CSV.Rows(path; reusebuffer=true)
        all_rows += 1
        day = Date(String(row.published_at[1:10]))
        year = Dates.year(day)
        FIRST_YEAR <= year <= LAST_YEAR || continue
        in_period += 1
        key = (String(row.source_id), year)
        counts[key] = get(counts, key, 0) + 1
        push!(get!(() -> Set{Date}(), days, key), day)
    end
    rows = [(source, year, counts[(source, year)], length(days[(source, year)]))
            for (source, year) in sort!(collect(keys(counts)))]
    write_csv(joinpath(OUT, "commonswire_source_year.csv"),
              ("source", "publication_year", "article_records", "publication_days"), rows)
    return (all_rows, in_period, length(unique(k[1] for k in keys(counts))))
end

function count_media_storms()
    base = joinpath(REPO, "data/raw/news/media-storms")
    full = joinpath(base, "storyClusterData.tsv.gz")
    unpacked = joinpath(REPO, "data/local/media-storms-full.tsv")
    sample = joinpath(base, "mediaStormArticles.tsv")
    if isfile(full) && !isfile(unpacked)
        mkpath(dirname(unpacked))
        partial = unpacked * ".part"
        open(partial, "w") do io
            run(pipeline(`gzip -cd $full`, stdout=io))
        end
        mv(partial, unpacked; force=true)
    end
    path = isfile(full) ? unpacked : sample
    isfile(path) || return ("missing", 0, 0, 0, 0, 0, 0, 0)
    counts = Dict{Tuple{String,Int,String,String},Int}()
    days = Dict{Tuple{String,Int,String,String},Set{Date}}()
    all_rows = 0
    in_period = 0
    known_state = 0
    source_days = Set{Tuple{String,String,Date}}()
    state_days = Set{Tuple{String,Date}}()
    city_days = Set{Tuple{String,String,Date}}()
    state_year_sources = Dict{Tuple{String,Int},Set{String}}()
    state_year_cities = Dict{Tuple{String,Int},Set{String}}()
    state_year_days = Dict{Tuple{String,Int},Set{Date}}()
    state_year_articles = Dict{Tuple{String,Int},Int}()
    reader = open(path, "r")
    try
        for row in CSV.Rows(reader; delim='\t', types=String, reusebuffer=true)
            all_rows += 1
            ismissing(row.date) && continue
            day = tryparse(Date, String(row.date))
            isnothing(day) && continue
            year = Dates.year(day)
            FIRST_YEAR <= year <= LAST_YEAR || continue
            ismissing(row.content) && continue
            isempty(strip(String(row.content))) && continue
            in_period += 1
            state = ismissing(row.state) ? "unknown" : strip(String(row.state))
            city = ismissing(row.city) ? "unknown" : strip(String(row.city))
            source = ismissing(row.source) ? "unknown" : strip(String(row.source))
            isempty(state) && (state = "unknown")
            isempty(city) && (city = "unknown")
            isempty(source) && (source = "unknown")
            known_state += state == "unknown" ? 0 : 1
            key = (state, year, source, city)
            counts[key] = get(counts, key, 0) + 1
            push!(get!(() -> Set{Date}(), days, key), day)
            push!(source_days, (state, source, day))
            if state != "unknown"
                state_year = (state, year)
                state_year_articles[state_year] = get(state_year_articles, state_year, 0) + 1
                push!(get!(() -> Set{String}(), state_year_sources, state_year), source)
                push!(get!(() -> Set{Date}(), state_year_days, state_year), day)
                push!(state_days, (state, day))
                if city != "unknown"
                    push!(get!(() -> Set{String}(), state_year_cities, state_year), city)
                    push!(city_days, (state, city, day))
                end
            end
        end
    finally
        close(reader)
    end
    rows = [(state, year, source, city, counts[(state, year, source, city)],
             length(days[(state, year, source, city)]))
            for (state, year, source, city) in sort!(collect(keys(counts)))]
    write_csv(joinpath(OUT, "media_storms_outlet_state_year_source.csv"),
              ("outlet_state", "publication_year", "source", "outlet_city",
               "article_records", "publication_days"), rows)
    state_rows = [(state, year, state_year_articles[(state, year)],
                   length(state_year_sources[(state, year)]),
                   length(state_year_days[(state, year)]),
                   length(get(state_year_cities, (state, year), Set{String}())))
                  for (state, year) in sort!(collect(keys(state_year_articles)))]
    write_csv(joinpath(OUT, "media_storms_outlet_state_year.csv"),
              ("outlet_state", "publication_year", "article_records", "sources",
               "state_publication_days", "outlet_cities"), state_rows)
    return (isfile(full) ? basename(full) : basename(sample), all_rows, in_period,
            known_state, length(source_days), length(state_days), length(city_days),
            length(unique(k[1] for k in keys(state_year_articles))))
end

mkpath(OUT)
cw = count_commonswire()
ms = count_media_storms()
open(joinpath(OUT, "downloaded_news.toml"), "w") do io
    TOML.print(io, Dict(
        "target_first_year" => FIRST_YEAR, "target_last_year" => LAST_YEAR,
        "commonswire" => Dict("snapshot" => "v0.3.0", "all_article_records" => cw[1],
            "in_period_article_records" => cw[2], "in_period_sources" => cw[3],
            "geography" => "not geocoded; no state assignment"),
        "media_storms" => Dict("file" => ms[1], "all_article_records" => ms[2],
            "in_period_full_text_records" => ms[3], "records_with_outlet_state" => ms[4],
            "distinct_outlet_state_source_days" => ms[5],
            "distinct_outlet_state_days" => ms[6],
            "distinct_outlet_city_days" => ms[7],
            "outlet_states" => ms[8],
            "geography" => "outlet location, not article event location")))
end
println("CommonsWire in-period records: ", cw[2],
        "; Media Storms in-period full-text records: ", ms[3],
        "; outlet-state records: ", ms[4])
