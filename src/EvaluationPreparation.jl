module EvaluationPreparation
using AhoCorasickAutomatons, Dates, SHA
export parse_damage, parse_count, local_time, episode_partition, positive_cutoffs,
       magnitude_bucket, select_episodes, normalize_hint, place_hints, stable_rank,
       url_key, normalized_copy_text, compile_place_hints, match_place_hints

stable_rank(parts...) = bytes2hex(sha256(join(string.(parts),"\0")))
normalize_hint(s) = strip(lowercase(replace(String(s),r"[^A-Za-z0-9]+"=>" ")))
normalized_copy_text(s) = lowercase(strip(replace(String(s),r"[ \t\r\n\f\v]+"=>" ")))
url_key(s) = replace(replace(String(s),r"^https?://(?:www\.)?"i=>""),r"#.*$"=>"")

compile_place_hints(hints) = AhoCorasickAutomaton([(" "*h*" ")=>i for(i,h) in enumerate(hints)];sort=true)
function match_place_hints(matcher,hints,text)
    normalized=" "*normalize_hint(text)*" "
    indices=sort!(unique(m.i for m in eachmatch(matcher,normalized)))
    hints[indices]
end

function parse_count(raw)
    isnothing(raw) && return (value=nothing,status="missing")
    text=strip(String(raw))
    isempty(text) && return (value=nothing,status="missing")
    occursin(r"^[0-9]+$",text) || return (value=nothing,status="unparsed")
    value=tryparse(Int64,text)
    isnothing(value) ? (value=nothing,status="unparsed") : (value=value,status="reported")
end

"""Exact nominal USD cents. Blank is missing; unsupported codes are never zero."""
function parse_damage(raw)
    isnothing(raw) && return (value=nothing,status="missing")
    text=strip(String(raw))
    isempty(text) && return (value=nothing,status="missing")
    m=match(r"^([0-9]*)(?:\.([0-9]+))?([KMB]?)$"i,text)
    isnothing(m) && return (value=nothing,status="unparsed")
    isempty(m[1]) && isnothing(m[2]) && return (value=nothing,status="unparsed")
    fraction=something(m[2],"")
    multiplier=Dict(""=>1,"K"=>1000,"M"=>1000000,"B"=>1000000000)[uppercase(m[3])]
    whole=isempty(m[1]) ? "0" : m[1]
    numerator=parse(BigInt,whole*fraction)*100*multiplier
    denominator=big(10)^length(fraction)
    rem(numerator,denominator)==0 || return (value=nothing,status="unparsed")
    value=div(numerator,denominator)
    value<=typemax(Int64) || return (value=nothing,status="unparsed")
    (value=Int64(value),status="reported")
end

function local_time(yearmonth,day,hhmm)
    any(isnothing,(yearmonth,day,hhmm)) && return (value=nothing,status="missing")
    try
        ym,d,t=parse.(Int,strip.(String.((yearmonth,day,hhmm))))
        date=Date(div(ym,100),rem(ym,100),d)
        if t==2400
            return (value=DateTime(date+Day(1)),status="reported_2400_rollover")
        end
        hour,minute=div(t,100),rem(t,100)
        0<=hour<=23 && 0<=minute<=59 || return (value=nothing,status="unparsed")
        (value=DateTime(date)+Hour(hour)+Minute(minute),status="reported")
    catch error
        error isa InterruptException && rethrow()
        (value=nothing,status="unparsed")
    end
end

function episode_partition(spans,cutoff::Date,guard_days;inspected=false)
    inspected && return "inspection_only"
    any(s -> isnothing(s[1]) || isnothing(s[2]) || s[2]<s[1],spans) && return "quarantine_invalid_date"
    first_date=minimum(s[1] for s in spans)
    last_date=maximum(s[2] for s in spans)
    last_date < cutoff-Day(guard_days) && return "development"
    first_date >= cutoff+Day(guard_days) && return "evaluation"
    "guard_band"
end

function positive_cutoffs(values,n=10)
    positives=sort!([v for v in values if !isnothing(v) && v>0])
    isempty(positives) && return Int64[]
    [positives[clamp(cld(k*length(positives),n),1,length(positives))] for k in 1:n]
end

function magnitude_bucket(parsed,cutoffs)
    if isnothing(parsed.value)
        return parsed.status in ("missing","missing_component") ? "missing" : "unparsed"
    end
    parsed.value==0 && return "zero"
    index=findfirst(c->parsed.value<=c,cutoffs)
    "positive_decile_"*lpad(isnothing(index) ? length(cutoffs) : index,2,'0')
end

function select_episodes(rows,fields,partition,quota,salt)
    selected=Set{String}()
    for field in fields
        buckets=sort!(unique(r["buckets"][field] for r in rows if r["partition"]==partition))
        for bucket in buckets
            ids=unique(String(r["episode_id"]) for r in rows if r["partition"]==partition && r["buckets"][field]==bucket)
            sort!(ids;by=id->stable_rank(salt,partition,field,bucket,id))
            union!(selected,first(ids,min(quota,length(ids))))
        end
    end
    selected
end

function place_hints(raw,counties,config)
    hints=Set{String}()
    admin=normalize_hint(something(raw["CZ_NAME"],""))
    matching_counties=String[]
    if raw["CZ_TYPE"]=="C"
        push!(matching_counties,String(raw["CZ_NAME"]))
    else
        for county in counties
            occursin(" "*normalize_hint(county)*" "," "*admin*" ") && push!(matching_counties,county)
        end
    end
    for county in matching_counties
        push!(hints,normalize_hint(county))
        for alias in get(config["county_aliases"],county,String[])
            push!(hints,normalize_hint(alias))
        end
    end
    for key in ("BEGIN_LOCATION","END_LOCATION")
        value=get(raw,key,nothing)
        isnothing(value) || push!(hints,normalize_hint(value))
    end
    ignored=Set(normalize_hint.(config["ignored_place_hints"]))
    sort!([h for h in hints if length(h)>=config["minimum_place_hint_characters"] && !(h in ignored)])
end
end
