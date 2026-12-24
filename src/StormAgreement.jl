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
const StormIndex = Dict{Tuple{Int,String,Int,String},Vector{Storm}}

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
    for r in CSV.Rows(csv; select=columns, reusebuffer=true, types=String, strict=true)
        key = event_key(r.STATE_FIPS,r.CZ_TYPE,r.CZ_FIPS,r.EVENT_TYPE)
        isnothing(key) && continue
        first_day = day(r.BEGIN_YEARMONTH, r.BEGIN_DAY)
        last_day = day(r.END_YEARMONTH, r.END_DAY)
        first_day <= last_day || error("Invalid event dates for $(r.EVENT_ID)")
        event = Storm(String(r.EVENT_ID), first_day, last_day,
                      dollars(r.DAMAGE_PROPERTY), dollars(r.DAMAGE_CROPS))
        push!(get!(Vector{Storm}, storms, key), event)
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
    all(k -> haskey(claim,k), ("place","time","cause","noaa")) || return unresolved
    q = claim["noaa"]
    key = event_key(get(q,"state_fips",nothing),get(q,"cz_type",nothing),
                    get(q,"cz_fips",nothing),get(q,"event_type",nothing))
    day = tryparse(Date, string(get(q,"date","")), dateformat"yyyy-mm-dd")
    (isnothing(key) || isnothing(day)) && return unresolved
    events = [e for e in get(storms,key,Storm[]) if e.first_day <= day <= e.last_day]
    ids = sort!([e.id for e in events])
    length(events) == 1 || return (; status=isempty(events) ? "unmatched" : "ambiguous",
                                    candidates=ids, amount_equal=nothing)
    event = only(events)
    kind = get(q,"damage_type","")
    total = kind == "property" ? event.property_usd : kind == "crops" ? event.crops_usd : nothing
    usd = get(q,"event_total_usd",nothing)
    assess = !isnothing(total) && haskey(claim,"amount") && usd isa Real &&
             !(usd isa Bool) && isfinite(usd) && usd >= 0
    (; status="unique", candidates=ids, amount_equal=assess ? total == usd : nothing)
end

function storm_summary(rows)
    checks = [x for r in rows for x in get(r,"noaa",[])]
    amounts = [x.amount_equal for x in checks if !isnothing(x.amount_equal)]
    (; status=counts(x.status for x in checks), comparable_totals=length(amounts),
       equal_totals=count(identity,amounts), fraction_equal=ratio(count(identity,amounts),length(amounts)))
end
