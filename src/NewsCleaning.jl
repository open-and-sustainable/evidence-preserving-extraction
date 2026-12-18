module NewsCleaning
using Dates, SHA, TOML, CSV, JSON3, CodecZlib
include("SourceRetrieval.jl")
using .SourceRetrieval

const REPO = dirname(@__DIR__)
const CONFIG = TOML.parsefile(joinpath(REPO, "config/sources.toml"))
const YEARS = CONFIG["target_period"]["first_year"]:CONFIG["target_period"]["last_year"]
const RAW = destination(REPO, "data/raw")
const CLEAN = destination(REPO, "data/clean/news")
const LOCAL = destination(REPO, "data/local/tmp")
const CODES = split("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC")
const STATES = Dict(zip(CODES, split("Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|Florida|Georgia|Hawaii|Idaho|Illinois|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington|West Virginia|Wisconsin|Wyoming|District of Columbia", '|')))
const CODES_BY_NAME = Dict(lowercase(name)=>String(code) for (code,name) in STATES)

value(x) = ismissing(x) || isnothing(x) ? "" : string(x)
label(x) = strip(replace(value(x), r"\s+"=>" ")) |> String
function statecode(name)
    s = label(name)
    uppercase(s) in CODES && return uppercase(s)
    get(CODES_BY_NAME, lowercase(s), "")
end

function cityname(name, state)
    city = label(name)
    isempty(state) && return ""
    parts = rsplit(city, ','; limit=2)
    length(parts) == 2 && statecode(last(parts)) == state && (city = label(first(parts)))
    lowercase(city) in ("", "unknown", "none", "null", "n/a", "nan", "statewide", lowercase(STATES[state])) ? "" : city
end

function publication_day(x)
    x isa AbstractString && occursin(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$", x) || return nothing
    tryparse(Date, x)
end

bump!(counts, k, n=1) = counts[k] = get(counts, k, 0) + n

function compressed(f, path)
    open(path, "w") do file
        out = GzipCompressorStream(file; level=2)
        try
            write(out, "") # Start a valid gzip member even if every record is excluded.
            f(out)
        finally
            close(out)
        end
    end
end

function scan_nela(path, output, years=YEARS)
    counts = Dict{String,Int}()
    compressed(output) do io
        for row in CSV.Rows(path; delim='\t', types=String, reusebuffer=true, strict=true)
            bump!(counts, "input")
            day = publication_day(row.date)
            state = statecode(row.state)
            if isnothing(day)
                bump!(counts,"invalid_or_missing_date")
            elseif !(year(day) in years)
                bump!(counts,"outside_period")
            elseif isempty(strip(value(row.content)))
                bump!(counts,"empty_text")
            elseif isempty(state)
                bump!(counts,"unknown_state")
            elseif isempty(label(row.source))
                bump!(counts,"unknown_source")
            else
                article = (date=string(day), state=state, city=cityname(row.city,state),
                    source=label(row.source), media_type="unspecified",
                    id=value(row.local_id), key=value(row.key), url=value(row.url),
                    title=value(row.title), content=value(row.content), author=value(row.author),
                    fips=value(row.fips), county=value(row.county), published=value(row.published))
                JSON3.write(io, article)
                write(io,'\n')
                bump!(counts,"candidates")
            end
        end
    end
    counts
end

function localarticle(row, years, counts)
    bump!(counts, "input")
    get(row, :is_news_article, false) === true || return bump!(counts, "not_flagged")
    day = publication_day(get(row, :publication_date, nothing))
    isnothing(day) && return bump!(counts, "invalid_or_missing_date")
    year(day) in years || return bump!(counts, "outside_period")
    body = get(row, :content, nothing)
    body isa String && !isempty(strip(body)) || return bump!(counts, "empty_text")
    code = get(row, :response_code, nothing)
    if !isnothing(code) && !(code isa Integer && 200 <= code < 300)
        return bump!(counts, "http_error")
    end
    loc = get(row, :location, nothing)
    state = isnothing(loc) ? "" : statecode(get(loc, :state, ""))
    isempty(state) && return bump!(counts, "unknown_state")
    outlet = label(get(row, :media_name, ""))
    isempty(outlet) && return bump!(counts, "unknown_source")
    city = cityname(get(loc, :city, ""), state)
    (date=string(day), state=state, city=city, source=outlet, media_type=value(get(row,:media_type,"")),
     id=value(get(row,:id,"")), url=value(get(row,:link,"")), expanded_url=value(get(row,:expanded_url,"")),
     title=value(get(row,:title,"")), content=body, platform=value(get(row,:source,"")),
     response_code=code, location=loc)
end

# Read the compressed JSONL directly from each member, including early query
# years which also contain articles published during the study period.
function scan_zip(archive, output, years=YEARS)
    members = readlines(`unzip -Z1 $archive`)
    groups = Dict{String,Vector{String}}()
    for name in members
        m = match(r"^3DLNews2/[12]-(?:Google|Twitter)/[1234]-(?:Newspaper|TV|Radio|Broadcast)/preprocessed_state/([A-Z]{2})/preprocessed_[a-z]+_articles_[A-Z]{2}_[0-9]{4}\.jsonl\.gz$", name)
        isnothing(m) && continue
        push!(get!(Vector{String}, groups, m[1]), name)
    end
    expected = TOML.parsefile(joinpath(REPO,"data/manifests/3dlnews2.toml"))["preprocessed_partitions"]
    sum(length, values(groups)) == expected || error("Unexpected ZIP structure")
    mkpath(output)
    mktempdir(LOCAL) do extracted
        # Info-ZIP supports the ZIP64 offsets in this distribution. Extract only
        # the validated names in bounded batches to avoid OS argument limits.
        for names in Iterators.partition(collect(Iterators.flatten(values(groups))), 1500)
            run(`unzip -qq -n $archive $names -d $extracted`)
        end
        scan_partitions(extracted, output, groups, years)
    end
end

function scan_partitions(extracted, output, groups, years)
    ordered = sort!(collect(keys(groups)); by=k->-length(groups[k]))
    stats = [Dict{String,Int}() for _ in ordered]
    conflicts = [Set{NTuple{3,String}}() for _ in ordered]
    Threads.@threads :dynamic for j in eachindex(ordered)
        partition = ordered[j]
        counts = stats[j]
        path = joinpath(output, partition * ".jsonl.gz")
        compressed(path) do out
            for member in groups[partition]
                path = destination(extracted, member)
                if iszero(filesize(path))
                    bump!(counts, "empty_members")
                    continue
                end
                io = GzipDecompressorStream(open(path, "r"))
                try
                    for line in eachline(io)
                        isempty(line) && continue
                        article = localarticle(JSON3.read(line), years, counts)
                        article isa NamedTuple || continue
                        if article.state != partition
                            bump!(counts, "folder_state_disagreements")
                            push!(conflicts[j], (article.state,article.city,article.source))
                        end
                        JSON3.write(out, article)
                        write(out, '\n')
                        bump!(counts, "candidates")
                    end
                finally
                    close(io)
                end
            end
        end
    end
    merge(+, stats...), union(conflicts...)
end

function eachrecord(f, path)
    open(path) do file
        io = GzipDecompressorStream(file)
        try
            for line in eachline(io)
                f(JSON3.read(line), line)
            end
        finally
            close(io)
        end
    end
end

const Digest = NTuple{4,UInt64}
digestkey(s) = Tuple(reinterpret(UInt64, sha256(s)))::Digest

# Keep updates and syndication at other outlets. Repeated captures of the
# same source, date, URL, headline and body contribute just once.
function deduplicate(stage, output, corpus, counts; conflicts=Set{NTuple{3,String}}())
    mkpath(output)
    paths = sort(filter(p->endswith(p, ".jsonl.gz"), readdir(stage;join=true)))
    stats = [Dict{String,Int}() for _ in paths]
    Threads.@threads :dynamic for i in eachindex(paths)
        src = paths[i]
        partition = first(split(basename(src), '.'))
        seen = Set{Digest}()
        compressed(joinpath(output,basename(src))) do out
            eachrecord(src) do r,line
                if corpus == "3dlnews2" && r.state != partition
                    bump!(stats[i],"conflicts")
                    return
                end
                if (r.state,r.city,r.source) in conflicts
                    bump!(stats[i],"other_copies_of_conflicting_outlets")
                    return
                end
                key = digestkey(join((r.state, r.city, r.source, r.date, r.url, r.title, r.content), '\0'))
                if key in seen
                    bump!(stats[i],"duplicate_captures")
                else
                    push!(seen,key)
                    write(out,line,'\n')
                    bump!(stats[i],"retained")
                end
            end
        end
    end
    totals = merge(+,stats...)
    pop!(totals,"conflicts",0) == get(counts,"folder_state_disagreements",0) || error("Conflict count mismatch")
    merge!(counts,totals)
    counts["retained"] + get(counts,"duplicate_captures",0) +
        get(counts,"other_copies_of_conflicting_outlets",0) +
        get(counts,"folder_state_disagreements",0) == counts["candidates"] || error("Incomplete stage")
    open(io->TOML.print(io,counts;sorted=true),joinpath(output,"counts.toml"),"w")
end
end
