# External benchmark only. County and forecast-zone codes belong to different
# namespaces. Never substitute the outlet location or publication date.
using TOML

struct Storm
    id::String
    first_day::Date
    last_day::Date
    property_usd::Union{Nothing,Float64}
    crops_usd::Union{Nothing,Float64}
end
const Area = Tuple{Int,String,Int}
struct StormIndex
    events::Dict{Tuple{Int,String,Int,String},Vector{Storm}}
    places::Dict{String,Set{Area}}
    types::Set{String}
end
StormIndex() = StormIndex(Dict(),Dict(),Set())

const POSTAL = Dict(zip(
    [1,2,4,5,6,8,9,10,11,12,13,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,
     31,32,33,34,35,36,37,38,39,40,41,42,44,45,46,47,48,49,50,51,53,54,55,56],
    split("AL AK AZ AR CA CO CT DE DC FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY")))

placekey(s) = lowercase(normalized(replace(s, r"[,\.]" => " ")))
function index_area!(index, area, name, state)
    nonblank(name) && nonblank(state) || return
    county = area[2]=="C"
    suffix = area[1]==22 ? " parish" : " county"
    base = placekey(name)
    aliases = county && !endswith(base,suffix) && !endswith(base," city") &&
              area[1] ∉ (2,11) ? [base,base*suffix] : [base]
    states = [placekey(state)]
    haskey(POSTAL,area[1]) && push!(states,lowercase(POSTAL[area[1]]))
    for alias in aliases, st in states
        push!(get!(Set{Area},index.places,alias*" "*st),area)
    end
end

function reported_date(value)
    s = replace(normalized(value),","=>"", "."=>"")
    if occursin(r"^\d{4}-\d{2}-\d{2}$",s)
        return tryparse(Date,s,dateformat"yyyy-mm-dd")
    end
    occursin(r"^(?:[A-Za-z]+ \d{1,2}|\d{1,2} [A-Za-z]+) \d{4}$",s) || return nothing
    for fmt in (dateformat"U d yyyy",dateformat"u d yyyy",dateformat"d U yyyy",dateformat"d u yyyy")
        day = tryparse(Date,s,fmt)
        !isnothing(day) && return day
    end
    nothing
end

function normalize_event(index,claim)
    all(f->haskey(claim,f),("place","time","cause")) || return nothing
    areas = get(index.places,placekey(claim["place"]),nothing)
    (isnothing(areas) || length(areas)!=1) && return nothing
    day = reported_date(claim["time"])
    isnothing(day) && return nothing
    hazard = lowercase(normalized(claim["cause"]))
    hazard in index.types || return nothing
    state, kind, code = only(areas)
    Row("state_fips"=>state,"cz_type"=>kind,"cz_fips"=>code,
        "date"=>string(day),"event_type"=>hazard)
end

function dollars(s)
    ismissing(s) && return nothing
    m = match(r"^([0-9]+(?:\.[0-9]+)?)([KMB]?)$", uppercase(strip(s)))
    isnothing(m) && return nothing
    parse(Float64,m[1]) * Dict(""=>1.0,"K"=>1e3,"M"=>1e6,"B"=>1e9)[m[2]]
end

function event_key(state, kind, area, hazard)
    (isnothing(state) || isnothing(area) || !nonblank(kind) || !(kind in ("C","Z","M")) ||
        !nonblank(hazard)) && return nothing
    s, code = tryparse(Int,string(state)), tryparse(Int,string(area))
    (isnothing(s) || isnothing(code) || !(1 <= s <= 99) || !(1 <= code <= 999)) &&
        return nothing
    (s, String(kind), code, lowercase(normalized(hazard)))
end

function index_details!(storms, csv)
    columns = [:EVENT_ID,:STATE_FIPS,:CZ_TYPE,:CZ_FIPS,:BEGIN_YEARMONTH,:BEGIN_DAY,
               :END_YEARMONTH,:END_DAY,:EVENT_TYPE,:DAMAGE_PROPERTY,:DAMAGE_CROPS]
    day(ym, d) = Date(parse(Int,ym) ÷ 100, parse(Int,ym) % 100, parse(Int,d))
    # The optional labels are used only as a gazetteer, before looking at dates or events.
    select = (i,k)->Symbol(k) in columns || Symbol(k) in (:STATE,:CZ_NAME)
    names_seen = Set{Tuple{Area,String,String}}()
    for r in CSV.Rows(csv; select, reusebuffer=true, types=String, strict=true)
        key = event_key(r.STATE_FIPS,r.CZ_TYPE,r.CZ_FIPS,r.EVENT_TYPE)
        isnothing(key) && continue
        first_day = day(r.BEGIN_YEARMONTH, r.BEGIN_DAY)
        last_day = day(r.END_YEARMONTH, r.END_DAY)
        first_day <= last_day || error("Invalid event dates for $(r.EVENT_ID)")
        event = Storm(String(r.EVENT_ID), first_day, last_day,
                      dollars(r.DAMAGE_PROPERTY), dollars(r.DAMAGE_CROPS))
        if hasproperty(r,:CZ_NAME) && hasproperty(r,:STATE) && nonblank(r.CZ_NAME) && nonblank(r.STATE)
            push!(names_seen,(key[1:3],String(r.CZ_NAME),String(r.STATE)))
        end
        push!(storms.types,last(key))
        push!(get!(Vector{Storm}, storms.events, key), event)
    end
    for (area,name,state) in names_seen
        index_area!(storms,area,name,state)
    end
    storms
end

function load_storms(repo)
    period = TOML.parsefile(destination(repo,"config/sources.toml"))["target_period"]
    files = only(source_collections(repo,"noaa"))["files"]
    root = destination(repo, "data/raw")
    storms = StormIndex()
    mktempdir(mkpath(destination(repo,"data/local/tmp"))) do tmp
        for y in period["first_year"]:period["last_year"]
            f = only(filter(f -> get(f,"year",nothing) == y && get(f,"table","") == "details", files))
            inspect_file(root,f)["status"] == "verified" || error("Unverified NOAA details for $y")
            path = destination(root, f["path"])
            csv = joinpath(tmp,"$y.csv")
            run(pipeline(`gzip -dc $path`, stdout=csv))
            index_details!(storms, csv)
            rm(csv)
        end
    end
    storms
end

function agreement(storms, claim)
    unresolved = (; status="insufficient", candidates=String[], amount_equal=nothing)
    all(k -> haskey(claim,k), ("place","time","cause")) || return unresolved
    q = get(()->normalize_event(storms,claim),claim,"noaa")
    isnothing(q) && return unresolved
    key = event_key(get(q,"state_fips",nothing),get(q,"cz_type",nothing),
                    get(q,"cz_fips",nothing),get(q,"event_type",nothing))
    day = tryparse(Date, string(get(q,"date","")), dateformat"yyyy-mm-dd")
    (isnothing(key) || isnothing(day)) && return unresolved
    events = [e for e in get(storms.events,key,Storm[]) if e.first_day <= day <= e.last_day]
    ids = sort!([e.id for e in events])
    length(events) == 1 || return (; status=isempty(events) ? "unmatched" : "ambiguous",
                                    candidates=ids, amount_equal=nothing, normalized=q)
    event = only(events)
    kind = get(q,"damage_type","")
    total = kind == "property" ? event.property_usd : kind == "crops" ? event.crops_usd : nothing
    usd = get(q,"event_total_usd",nothing)
    assess = !isnothing(total) && haskey(claim,"amount") && usd isa Real &&
             !(usd isa Bool) && isfinite(usd) && usd >= 0
    (; status="unique", candidates=ids, amount_equal=assess ? total == usd : nothing, normalized=q)
end

function storm_summary(rows)
    checks = [x for r in rows for x in get(r,"noaa",[])]
    amounts = [x.amount_equal for x in checks if !isnothing(x.amount_equal)]
    (; status=counts(x.status for x in checks), comparable_totals=length(amounts),
       equal_totals=count(identity,amounts), fraction_equal=ratio(count(identity,amounts),length(amounts)))
end
