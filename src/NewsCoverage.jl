module NewsCoverage
using Dates, CSV, TOML
include("NewsCleaning.jl")
using .NewsCleaning: YEARS, STATES, CODES, REPO, CLEAN, Digest, digestkey, eachrecord, publication_day
using .NewsCleaning.SourceRetrieval: destination

const CORPORA = ("3dlnews2", "media_storms")
const Group = Tuple{String, String, Int, String, String, String}
mutable struct Observations
    articles::Int
    days::BitSet
end
Observations() = Observations(0, BitSet())

function observe!(groups, key, day)
    obs = get!(Observations, groups, key)
    obs.articles += 1
    push!(obs.days, dayofyear(day))
end

function scan_file(path, id, years)
    groups = Dict{Group, Observations}()
    texts = Set{Digest}()
    shard = first(split(basename(path), '.'))
    eachrecord(path) do r, _
        d = publication_day(r.date)
        !isnothing(d) && year(d) in years || error("Invalid publication date in $path")
        haskey(STATES, r.state) && !isempty(strip(r.source)) || error("Missing outlet in $path")
        id == "3dlnews2" && r.state != shard && error("Conflicting state in $path")
        isempty(strip(r.content)) && error("Empty article in $path")
        observe!(groups, (id, r.state, year(d), r.city, r.source, r.media_type), d)
        push!(texts, digestkey(r.content))
    end
    (;groups, texts)
end

function scan(base=CLEAN; years=YEARS)
    stats = Dict(id => TOML.parsefile(destination(base,"$id/counts.toml")) for id in CORPORA)
    inputs = [(id,destination(base,joinpath(id,f))) for id in CORPORA
              for f in readdir(destination(base,id)) if endswith(f,".jsonl.gz")]
    sort!(inputs; by=x->-filesize(x[2]))
    scans = Vector{NamedTuple}(undef, length(inputs))
    Threads.@threads :dynamic for i in eachindex(inputs)
        id,path = inputs[i]
        scans[i] = scan_file(path, id, years)
    end
    groups = Dict{Group, Observations}()
    alltexts = Set{Digest}()
    totals = Dict{String,Int}()
    for id in CORPORA
        texts = Set{Digest}()
        for (i,(corpus,_)) in enumerate(inputs)
            id == corpus || continue
            merge!(groups, scans[i].groups)
            union!(texts, scans[i].texts)
        end
        union!(alltexts, texts)
        totals[id] = length(texts)
        n = sum(o.articles for (k,o) in groups if k[1] == id; init=0)
        n == stats[id]["retained"] || error("Retained article count mismatch for $id")
    end
    totals["combined"] = length(alltexts)
    (;groups, stats, totals)
end

# Union days within a calendar year. Multiple articles and different outlets
# on the same date count once for a given state or city.
function metrics(groups)
    dates = Dict{Int,BitSet}()
    states = Dict{Tuple{String,Int},BitSet}()
    cities = Dict{Tuple{String,String,Int},BitSet}()
    sources = Dict{Tuple{String,String,String,String,Int},BitSet}()
    counts = Dict(id=>0 for id in CORPORA)
    missing_city = 0
    for ((id,st,y,city,src,_),o) in groups
        counts[id] += o.articles
        union!(get!(BitSet,dates,y),o.days)
        union!(get!(BitSet,states,(st,y)),o.days)
        if !isempty(city)
            union!(get!(BitSet,cities,(st,lowercase(city),y)),o.days)
        else
            missing_city += o.articles
        end
        union!(get!(BitSet,sources,(id,st,lowercase(city),src,y)),o.days)
    end
    days(d) = sum(length, values(d); init=0)
    labels(d) = length(Set(Base.front(k) for k in keys(d)))
    edge(f) = isempty(dates) ? "" : let y=f(keys(dates))
        string(Date(y)+Day(f(dates[y])-1))
    end
    (;articles=sum(values(counts)), articles_3dlnews2=counts["3dlnews2"],
     articles_media_storms=counts["media_storms"], publication_days=days(dates),
     first_date=edge(minimum), last_date=edge(maximum), jurisdictions=labels(states),
     state_days=days(states), cities=labels(cities), city_days=days(cities),
     articles_without_city=missing_city, source_labels=labels(sources), source_days=days(sources))
end

function publish(result; out=destination(REPO,"data/coverage"), years=YEARS)
    (;groups,stats,totals) = result
    mkpath(out)
    summary = Dict{String,Any}("first_year"=>first(years), "last_year"=>last(years),
                               "cleaning"=>stats)
    for id in (CORPORA..., "combined")
        m = metrics((k,o) for (k,o) in groups if id == "combined" || k[1] == id)
        summary[id] = Dict(string(k)=>v for (k,v) in pairs(m) if !startswith(string(k),"articles_"))
        summary[id]["articles_without_city"] = m.articles_without_city
        summary[id]["distinct_exact_texts"] = totals[id]
    end
    sy = Dict{Tuple{String,Int},Dict{Group,Observations}}()
    for (k,o) in groups
        get!(Dict{Group,Observations},sy,(k[2],k[3]))[k] = o
    end
    states = [(;state=st, name=STATES[st], year=y,
               metrics(get(sy,(st,y),Dict{Group,Observations}()))...)
              for st in sort(collect(CODES); by=c->STATES[c]) for y in years]
    annual = [(;year=y,metrics((k,o) for (k,o) in groups if k[3]==y)...) for y in years]
    for metric in (:articles, :state_days, :city_days, :source_days)
        sum(r->r[metric],states) == sum(r->r[metric],annual) ==
            summary["combined"][string(metric)] || error("Coverage totals disagree for $metric")
    end
    sources = [(;corpus=id, state=st, year=y, city, source=src, media_type=kind,
                articles=o.articles, publication_days=length(o.days),
                first_date=Date(y)+Day(first(o.days)-1), last_date=Date(y)+Day(last(o.days)-1))
               for ((id,st,y,city,src,kind),o) in sort!(collect(groups); by=first)]
    CSV.write(destination(out,"state_year_source.csv"),sources)
    CSV.write(destination(out,"state_year.csv"),states)
    CSV.write(destination(out,"year.csv"),annual)
    open(io->TOML.print(io,summary;sorted=true),destination(out,"downloaded_news.toml"),"w")
    heatmap(destination(out,"state_year.svg"), states, years)
end

function heatmap(path, rows, years)
    width = 180 + 39 * length(years)
    height = 126 + 20 * length(CODES)
    colors = ("#f1f3f5","#def1f1","#aadeda","#75c3bf","#318782","#105550")
    levels = (0,1,31,91,181,301)
    open(path, "w") do io
        println(io, """<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="$height" viewBox="0 0 $width $height" role="img">
<title>Observed publication days by outlet state and year</title>
<rect width="100%" height="100%" fill="white"/>
<g font-family="sans-serif" font-size="12" fill="#142b32">
<text x="12" y="28" font-weight="bold" font-size="20">Days with at least one article</text>
<text x="12" y="50" font-size="13">Outlet location · 3DLNews2 and Media Storms/NELA combined · Each date counts once per jurisdiction.</text>""")
        for (i,label) in enumerate(("0","1–30","31–90","91–180","181–300","301–366"))
            x = 12 + 105(i-1)
            println(io,"""<rect x="$x" y="63" width="18" height="13" fill="$(colors[i])"/><text x="$(x+24)" y="74">$label</text>""")
        end
        println(io,"""<g text-anchor="middle"><g font-weight="bold">""")
        for (i,year) in enumerate(years)
            println(io,"""<text x="$(187+39(i-1))" y="99">$year</text>""")
        end
        println(io,"</g>")
        for (i,r) in enumerate(rows)
            row,col = divrem(i-1,length(years))
            x,y = 168 + 39col, 106 + 20row
            n = r.state_days
            level = count(t->n>=t,levels)
            color = level > 4 ? "white" : "#142b32"
            col == 0 && println(io,"""<text text-anchor="start" x="12" y="$(y+14)">$(r.name)</text>""")
            println(io,"""<g><title>$(r.name) $(r.year) · $(r.articles) articles · $(r.source_labels) source labels</title><rect x="$x" y="$y" width="38" height="19" fill="$(colors[level])"/><text x="$(x+19)" y="$(y+14)" fill="$color">$n</text></g>""")
        end
        println(io,"</g></g></svg>")
    end
end
end
