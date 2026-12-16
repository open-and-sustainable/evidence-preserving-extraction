module DateReader
# Claim date as written -> date interval, anchored on the publication date
# (date_rules v5, link-proposals-v9). Julia only; the words come from a language
# table (config/date-rules/*.toml). It follows the rules of date_rules v4, which
# used an external date library:
# 1. no date written: on or up to `unstated_window_days` before publication;
# 2. dates are read from the phrase (a date inside a longer phrase counts:
#    "late Tuesday" -> Tuesday) and widened to their period (day, week, month,
#    year); when the phrase holds several dates they must all agree;
# 3. dates without a year take the most recent one not after publication; a
#    weekday is the most recent such day before publication (one to seven days);
# 4. intervals are capped at publication; a date after publication is unresolved;
#    so is a date relative to another event ("a week later", "the next day") and
#    any phrase without a readable date ("last summer", "the Christmas freeze").
# Deliberate differences from v4: "last <month>" is the occurrence before the
# current one ("last July" in a July article is the previous year's July), "the
# last/past N days|weeks|..." is the span up to publication, and a phrase that
# only gives a time of day ("about 1 p.m.") states no date and gets the window of
# rule 1. Only the date as written and the publication date are used.
using Dates, TOML
export load_date_table, resolve_date_v5

function load_date_table(path)
    t = TOML.parsefile(path); m = t["markers"]
    (version=t["version"], language=t["language"], months=Dict{String,Int}(t["months"]), weekdays=Dict{String,Int}(t["weekdays"]),
        numbers=Dict{String,Int}(t["numbers"]), units=Dict{String,String}(t["units"]), day_offsets=Dict{String,Int}(t["day_offsets"]),
        current=Set(m["current"]), previous=Set(m["previous"]), span=Set(m["span"]), ago=Set(m["ago"]),
        relative_always=Set(m["relative_always"]), relative_with_unit=Set(m["relative_with_unit"]), period_qualifiers=Set(m["period_qualifiers"]),
        night=Set(m["night"]), day_parts=Set(m["day_parts"]), time_of_day=Set(m["time_of_day"]), fillers=Set(m["fillers"]))
end

result(status, interval) = Dict{String,Any}("status" => status, "interval" => interval,
    "dates" => !isnothing(interval) && interval[1] == interval[2] ? [string(interval[1])] : String[])

# Lower-case word and number tokens. Clock times become "clocktime", "a.m."/"p.m." become "am"/"pm",
# ordinals lose their suffix ("26th" -> "26"). Numeric dates ("12/25/98") and year ranges ("1997-98")
# become "unreadable": their order or extent is not stated in words, so the phrase stays unresolved.
function tokens(raw)
    text = lowercase(replace(raw, '’' => '\''))
    text = replace(text, r"\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\b" => " unreadable ")
    text = replace(text, r"\b\d{4}\s*[-–/]\s*\d{2,4}\b" => " unreadable ")
    text = replace(text, r"\b\d{1,2}:\d{2}\b" => " clocktime ")
    text = replace(text, r"\b([ap])\.\s*m\b\.?" => s" \1m ")
    words = [m.match for m in eachmatch(r"[a-z]+|\d+[a-z]*", text)]
    out = String[]
    for (i, w) in enumerate(words)
        ordinal = match(r"^(\d+)(?:st|nd|rd|th)$", w); isnothing(ordinal) || (w = ordinal[1])
        occursin(r"^\d+(?:am|pm)$", w) && (push!(out, "clocktime"); continue)
        # A number directly followed by am/pm/o'clock is a clock time.
        all(isdigit, w) && i < length(words) && words[i+1] in ("am", "pm", "o") && (push!(out, "clocktime"); continue)
        w == "o" && i < length(words) && words[i+1] == "clock" && (push!(out, "oclock"); continue)
        (w == "clock" && i > 1 && words[i-1] == "o") && continue
        push!(out, String(w))
    end
    out
end

number(t, w) = all(isdigit, w) ? parse(Int, w) : get(t.numbers, w, nothing)
shift(date, unit, n) = unit == "day" ? date + Day(n) : unit == "week" ? date + Week(n) : unit == "month" ? date + Month(n) : date + Year(n)
function widen(date, unit)
    unit == "week" && return (date - Day(dayofweek(date) - 1), date - Day(dayofweek(date) - 1) + Day(6))
    unit == "month" && return (firstdayofmonth(date), lastdayofmonth(date))
    unit == "year" && return (Date(year(date), 1, 1), Date(year(date), 12, 31))
    (date, date)
end
day_or_nothing(y, m, d) = 1 <= d <= daysinmonth(y, m) ? Date(y, m, d) : nothing
year_token(w) = length(w) == 4 && all(isdigit, w) && 1800 <= parse(Int, w) <= 2100
day_token(w) = 1 <= length(w) <= 2 && all(isdigit, w) && 1 <= parse(Int, w) <= 31

# Each mention is (kind, first, last, period); kind "weekday" mentions are checked against full dates.
function mentions(t, w, pub)
    found = Tuple{String,Date,Date,String}[]; used = falses(length(w)); n = length(w)
    previous(i) = i > 1 && w[i-1] in t.previous
    for i in 1:n
        used[i] && continue
        x = w[i]
        if haskey(t.months, x)
            m = t.months[x]
            if i < n && day_token(w[i+1])
                d = parse(Int, w[i+1]); y = i + 1 < n && year_token(w[i+2]) ? parse(Int, w[i+2]) : nothing
                date = day_or_nothing(something(y, year(pub)), m, d); isnothing(date) && continue
                isnothing(y) && date > pub && (date = day_or_nothing(year(pub) - 1, m, d); isnothing(date) && continue)
                push!(found, ("date", date, date, "day")); used[i:i+(isnothing(y) ? 1 : 2)] .= true
            elseif i > 1 && !used[i-1] && day_token(w[i-1])
                d = parse(Int, w[i-1]); y = i < n && year_token(w[i+1]) ? parse(Int, w[i+1]) : nothing
                date = day_or_nothing(something(y, year(pub)), m, d); isnothing(date) && continue
                isnothing(y) && date > pub && (date = day_or_nothing(year(pub) - 1, m, d); isnothing(date) && continue)
                push!(found, ("date", date, date, "day")); used[i-1:i+(isnothing(y) ? 0 : 1)] .= true
            elseif i < n && year_token(w[i+1])
                start = Date(parse(Int, w[i+1]), m, 1)
                push!(found, ("date", widen(start, "month")..., "month")); used[i:i+1] .= true
            else
                start = Date(year(pub), m, 1); start > pub && (start -= Year(1))
                # "last July": the occurrence before the current one, never the current month.
                previous(i) && month(pub) == m && year(start) == year(pub) && (start -= Year(1))
                push!(found, ("date", widen(start, "month")..., "month")); used[i] = true
            end
        elseif haskey(t.weekdays, x)
            back = mod(dayofweek(pub) - t.weekdays[x], 7); back = back == 0 ? 7 : back
            push!(found, ("weekday", pub - Day(back), pub - Day(back), "day")); used[i] = true
        elseif year_token(x)
            push!(found, ("date", widen(Date(parse(Int, x), 1, 1), "year")..., "year")); used[i] = true
        elseif haskey(t.day_offsets, x)
            push!(found, ("date", pub + Day(t.day_offsets[x]), pub + Day(t.day_offsets[x]), "day")); used[i] = true
        elseif x in t.night && previous(i)
            push!(found, ("date", pub - Day(1), pub - Day(1), "day")); used[i-1:i] .= true
        elseif x in t.day_parts && i > 1 && w[i-1] in t.current
            push!(found, ("date", pub, pub, "day")); used[i-1:i] .= true
        elseif haskey(t.units, x) && i > 1
            unit = t.units[x]
            # "three weeks ago": the date that many units before publication, widened to the unit.
            if i < n && w[i+1] in t.ago && !isnothing(number(t, w[i-1]))
                push!(found, ("date", widen(shift(pub, unit, -number(t, w[i-1])), unit)..., unit)); used[i-1:i+1] .= true
            # "the last two weeks", "the past three days": the span up to publication.
            elseif i > 2 && !isnothing(number(t, w[i-1])) && (w[i-2] in t.previous || w[i-2] in t.span)
                push!(found, ("date", shift(pub, unit, -number(t, w[i-1])), pub, "span")); used[i-2:i] .= true
            elseif unit != "day" && w[i-1] in t.current
                push!(found, ("date", widen(pub, unit)..., unit)); used[i-1:i] .= true
            elseif unit != "day" && w[i-1] in t.previous
                push!(found, ("date", widen(shift(pub, unit, -1), unit)..., unit)); used[i-1:i] .= true
            elseif w[i-1] in t.span
                push!(found, ("date", shift(pub, unit, -1), pub, "span")); used[i-1:i] .= true
            end
        end
    end
    found
end

function resolve_date_v5(raw, publication, t; unstated_window_days=7)
    isnothing(publication) && return result(isnothing(raw) ? "missing_date" : "no_publication_anchor", nothing)
    pub = Date(first(publication, 10)); window = (pub - Day(unstated_window_days), pub)
    isnothing(raw) && return result("unstated_date_publication_window", window)
    w = tokens(raw)
    "unreadable" in w && return result("unresolved_date_expression", nothing)
    # "earlier this year": the relative word only qualifies the period.
    relative = [x for (i, x) in enumerate(w) if !(x in t.period_qualifiers && i < length(w) && (w[i+1] in t.current || w[i+1] in t.previous))]
    any(in(t.relative_always), relative) && return result("unresolved_relative_to_another_date", nothing)
    any(in(t.relative_with_unit), relative) && any(x -> haskey(t.units, x), w) && return result("unresolved_relative_to_another_date", nothing)
    found = mentions(t, w, pub)
    if isempty(found)
        content = filter(x -> !(x in t.fillers), w)
        !isempty(content) && all(x -> x in t.time_of_day || x == "clocktime", content) && return result("time_of_day_only_publication_window", window)
        return result("unresolved_date_expression", nothing)
    end
    # A weekday written with a full date ("Monday, Oct. 27") is redundant when it names that date's weekday.
    days = [f for f in found if f[1] == "date" && f[4] == "day"]
    weekdays = [f for f in found if f[1] == "weekday"]
    if !isempty(days) && !isempty(weekdays)
        all(wd -> any(d -> dayofweek(d[2]) == dayofweek(wd[2]), days), weekdays) || return result("unresolved_conflicting_dates_in_expression", nothing)
        found = days
    end
    length(unique((f[2], f[3]) for f in found)) == 1 || return result("unresolved_conflicting_dates_in_expression", nothing)
    _, first_date, last_date, period = first(found)
    first_date > pub && return result("resolved_after_publication_unresolved", nothing)
    result("resolved_" * period, (first_date, min(last_date, pub)))
end
end
