module ReferenceMatchingV3
# Link proposals v3. Changes from v2, nothing else:
# 1. A claim place that names a Census place (city, town or CDP) proposes county
#    rows in that place's county. Places written relative to a named place
#    ("north of Sacramento") are proposed but marked as relative.
# 2. A claim date may fall up to `post_end_days` after the reference row ends,
#    because articles report the state of an event after it has ended.
# Optional (link-proposals-v4): forecast-zone rows mapped to counties through the
# current NWS zone-county file, used only where the zone code and name still
# agree; and "X County"/"X counties" mentions in claim places. Proposals stay
# unconfirmed, and the function receives no damage or count values.
# Optional (link-proposals-v5): forecast-zone rows also take the counties named
# in their NOAA event narrative (else episode narrative), e.g. "Fresno/Madera/
# Merced". Only place names are read from narratives, never numbers.
# Optional (link-proposals-v6, date_rules = "v3"): claim dates resolve to an
# interval. An unstated date or a time of day only means "on or shortly before
# publication"; month-day and month without a year take the publication year;
# common relative phrases ("last week", "this month") become windows. Years,
# named events and phrases relative to other events stay unresolved.
# Optional (link-proposals-v7, capitalised_places): a Census place counts only
# when written capitalised, so "Giumarra vineyard" no longer resolves to the
# Sacramento County CDP "Vineyard".
# Optional (link-proposals-v8): places resolve through GeoNames (load_geonames),
# which exists for every country, and dates through a `date_resolver` such as
# DateWindows.resolve_date_v4 (multilingual dateparser) instead of English rules.
using Dates, TOML
using ..ReferenceMatchingV2: resolve_date_v2, location_relation, normalise
export load_geonames, load_gazetteer, load_regions, gazetteer_places, propose_episodes_v3, load_zone_crosswalk, attach_zone_counties!, attach_narrative_places!, resolve_date_v3

const RELATIVE_PREFIX = r"\b(?:north|south|east|west|northeast|northwest|southeast|southwest|near|outside)(?: of)?\s*$"

"""Read GeoNames features of one first-order unit (link-proposals-v8): normalised name (and ASCII name) =>
normalised names of the second-order units (US counties) holding a feature of that name. Features without a
second-order code (regions, offshore features) are skipped. The same files exist for every country."""
function load_geonames(table, admin2_path; country="US", admin1="CA", classes=("P", "A", "L", "T"))
    units = Dict{String,String}()
    for line in eachline(admin2_path)
        field = split(line, '\t')
        code = split(field[1], '.')
        (code[1] == country && code[2] == admin1) || continue
        units[code[3]] = normalise(replace(field[2], r"\s+(?:County|Parish|Borough|Census Area|Municipality)$" => ""))
    end
    places = Dict{String,Set{String}}()
    for line in eachline(table)
        field = split(line, '\t')
        (field[9] == country && field[11] == admin1 && field[7] in classes && haskey(units, field[12])) || continue
        for name in unique((field[2], field[3]))
            key = normalise(name)
            isempty(key) || push!(get!(places, key, Set{String}()), units[field[12]])
        end
    end
    places
end

"""Read Census place-by-county rows for one state: normalised place name => normalised county names."""
function load_gazetteer(path; state="CA")
    places = Dict{String,Set{String}}()
    open(path) do io
        header = split(readline(io), '|')
        column = Dict(name => i for (i, name) in enumerate(header))
        for line in eachline(io)
            field = split(line, '|')
            field[column["STATE"]] == state || continue
            name = normalise(replace(field[column["PLACENAME"]], r"\s+(?:city|town|CDP)$" => ""))
            county = normalise(replace(field[column["COUNTYNAME"]], r"\s+County$" => ""))
            isempty(name) || push!(get!(places, name, Set{String}()), county)
        end
    end
    places
end

const PLACE_FUNCTION_WORDS = Set(["of", "the", "and", "de", "del", "la", "las", "los", "el", "by", "on", "in", "at"])
"""True when every word of a matched place name is capitalised as written (function words excepted), so that
common words such as 'vineyard' or 'valley' in running text do not resolve to Census places."""
function capitalised_as_written(cased, span)
    words = split(cased[span])
    !isempty(words) && isuppercase(first(first(words))) &&
        all(w -> lowercase(w) in PLACE_FUNCTION_WORDS || isuppercase(first(w)) || isdigit(first(w)), words)
end

"""True when the matched words are not part of a longer capitalised name: the word just before or after,
joined only by spaces, is not capitalised (function words excepted). 'Gulf Coast' does not yield 'Gulf',
'Ortega Highway' does not yield 'Ortega', 'New Orleans' does not yield 'Orleans' (link-proposals-v8)."""
function standalone_name(place, first_word, n_words)
    tokens = collect(eachmatch(r"[A-Za-z0-9]+", place))
    last_word = first_word + n_words - 1
    (first_word < 1 || last_word > length(tokens)) && return true
    joined(a, b) = all(isspace, place[a.offset + ncodeunits(a.match):prevind(place, b.offset)])
    capital(t) = isuppercase(first(t.match)) && !(lowercase(t.match) in PLACE_FUNCTION_WORDS)
    before = first_word > 1 && joined(tokens[first_word-1], tokens[first_word]) && capital(tokens[first_word-1])
    after = last_word < length(tokens) && joined(tokens[last_word], tokens[last_word+1]) && capital(tokens[last_word+1])
    !(before || after)
end

"""Regional names (config/regions/*.toml) -> county sets, checked against the state's known counties."""
function load_regions(path, known_counties)
    table = TOML.parsefile(path)["regions"]; resolved = Dict{String,Set{String}}()
    sets = Dict{String,Set{String}}()
    for (key, region) in table
        haskey(region, "complement_of") && continue
        sets[key] = get(region, "all_counties", false) ? Set(known_counties) : Set(normalise.(region["counties"]))
        issubset(sets[key], known_counties) || error("Region $key names unknown counties: $(setdiff(sets[key], known_counties))")
    end
    for (key, region) in table
        haskey(region, "complement_of") && (sets[key] = setdiff(Set(known_counties), sets[region["complement_of"]]))
        for name in region["names"]
            haskey(resolved, normalise(name)) && error("Region name listed twice: $name")
            resolved[normalise(name)] = sets[key]
        end
    end
    resolved
end

"""Census places (and, optionally, county mentions) named in a place string. A name inside a longer matched name is dropped.
With `capitalised_places`, a Census place counts only when written capitalised (link-proposals-v7). With `regions`
(link-proposals-v10), regional names add their counties, flagged `region`."""
function gazetteer_places(place, gazetteer; county_mentions=false, bare_counties=nothing, capitalised_places=false, proper_noun_boundaries=false, regions=nothing)
    isnothing(place) && return Dict{String,Any}[]
    text = " " * normalise(place) * " "
    cased = " " * strip(replace(place, r"[^A-Za-z0-9]+" => " ")) * " "  # same positions as `text`, case kept
    length(cased) == length(text) || (cased = uppercase(text))           # non-ASCII edge case: do not filter
    words = Set(split(text))
    found = Tuple{UnitRange{Int},String}[]
    for name in keys(gazetteer)
        all(w -> w in words, split(name)) || continue
        for span in findall(" " * name * " ", text)
            inner = first(span)+1:last(span)-1
            capitalised_places && !capitalised_as_written(cased, inner) && continue
            proper_noun_boundaries && length(cased) == length(text) &&
                !standalone_name(place, count(==(' '), text[1:first(inner)-1]), length(split(name))) && continue
            push!(found, (inner, name))
        end
    end
    lookup = copy(gazetteer)
    if county_mentions
        for county in union(values(gazetteer)...), suffix in (" county", " counties")
            for span in findall(" " * county * suffix * " ", text)
                push!(found, (first(span)+1:last(span)-1, county * suffix))
                lookup[county * suffix] = Set([county])
            end
        end
    end
    if !isnothing(bare_counties)
        for county in bare_counties
            all(w -> w in words, split(county)) || continue
            for span in findall(" " * county * " ", text)
                push!(found, (first(span)+1:last(span)-1, "county:" * county))
                lookup["county:" * county] = Set([county])
            end
        end
    end
    if !isnothing(regions)
        for (name, counties) in regions
            all(w -> w in words, split(name)) || continue
            for span in findall(" " * name * " ", text)
                occursin(r"^\d", text[last(span)+1:end]) && continue   # "California 1" is a road
                push!(found, (first(span)+1:last(span)-1, "region:" * name))
                lookup["region:" * name] = counties
            end
        end
    end
    kept = filter(found) do (span, name)
        !any(other -> other[1] != span && first(other[1]) <= first(span) && last(span) <= last(other[1]), found)
    end
    map(sort(unique(kept); by=x -> (first(x[1]), x[2]))) do (span, name)
        prefix = text[1:first(span)-1]
        Dict{String,Any}("place_name" => name, "counties" => sort(collect(lookup[name])),
            "relative" => occursin(RELATIVE_PREFIX, prefix), "region" => startswith(name, "region:"))
    end
end

const ZONE_GENERIC = Set(split("county counties and of the including mountains mountain valley valleys coast coastal area areas region interior northern southern eastern western central north south east west lower upper"))
zone_tokens(name) = setdiff(Set(split(normalise(name))), ZONE_GENERIC)

"""Current NWS zone-county file for one state: zone code => (normalised zone name, county set)."""
function load_zone_crosswalk(path; state="CA")
    zones = Dict{String,Any}()
    for line in eachline(path)
        field = split(line, '|')
        length(field) == 11 && field[1] == state || continue
        entry = get!(zones, lpad(field[2], 3, '0'), Dict{String,Any}("name" => field[4], "counties" => Set{String}()))
        push!(entry["counties"], normalise(field[6]))
    end
    zones
end

"""Attach counties to forecast-zone frames only where the NOAA zone name still agrees with the current zone of that code."""
function attach_zone_counties!(frames, zones)
    status = Dict{String,Int}()
    for frame in frames
        frame["administrative_type"] == "Z" || continue
        entry = get(zones, lpad(string(frame["administrative_code"]), 3, '0'), nothing)
        outcome = isnothing(entry) ? "zone_code_absent_from_current_file" :
            isempty(intersect(zone_tokens(frame["administrative_name"]), zone_tokens(entry["name"]))) ? "zone_name_disagrees_definition_changed" :
            "zone_code_and_name_agree"
        outcome == "zone_code_and_name_agree" && (frame["zone_counties"] = entry["counties"])
        frame["zone_crosswalk"] = outcome
        status[outcome] = get(status, outcome, 0) + 1
    end
    status
end

"""Counties named in each forecast-zone row's event narrative, else its episode narrative (names only)."""
function attach_narrative_places!(frames, narratives, gazetteer; bare_county_exclusions=String[])
    bare = setdiff(union(values(gazetteer)...), Set(normalise.(bare_county_exclusions)))
    cache = Dict{String,Set{String}}(); status = Dict{String,Int}()
    counties_in(text) = isnothing(text) ? Set{String}() : get!(cache, text) do
        Set(c for p in gazetteer_places(text, gazetteer; county_mentions=true, bare_counties=bare) for c in p["counties"])
    end
    for frame in frames
        frame["administrative_type"] == "Z" || continue
        event_text, episode_text = get(narratives, frame["event_id"], (nothing, nothing))
        source = "no_place_named_in_narratives"
        for (label, text) in (("event_narrative", event_text), ("episode_narrative", episode_text))
            counties = counties_in(text)
            isempty(counties) && continue
            frame["narrative_counties"] = counties; frame["narrative_place_source"] = label; source = label
            break
        end
        status[source] = get(status, source, 0) + 1
    end
    status
end

function county_relation(counties, suffix, places)
    matches = filter(p -> !isempty(intersect(counties, p["counties"])), places)
    isempty(matches) && return nothing
    # A region counts only where no more specific place of the claim matches; it then ranks below every place.
    specific = filter(p -> !get(p, "region", false), matches)
    isempty(specific) && return ("region_in_$(suffix)_extent_unverified", join(sort([p["place_name"] for p in matches]), ";"))
    matches = specific
    relative = all(p -> p["relative"], matches)
    (relative ? "relative_to_census_place_$(suffix)_unverified" : "census_place_in_$(suffix)_extent_unverified",
        join(sort([p["place_name"] for p in matches]), ";"))
end

function place_relation(place, frame, places)
    literal = location_relation(place, frame)
    isnothing(literal) || return (literal, nothing)
    if frame["administrative_type"] == "C"
        return something(county_relation(Set([normalise(frame["administrative_name"])]), "county", places), (nothing, nothing))
    end
    narrative_suffix = get(frame, "narrative_place_source", "") == "event_narrative" ? "zone_event_narrative_county" : "zone_episode_narrative_county"
    for (key, suffix) in (("narrative_counties", narrative_suffix), ("zone_counties", "zone_county"))
        haskey(frame, key) || continue
        relation = county_relation(frame[key], suffix, places)
        isnothing(relation) || return relation
    end
    (nothing, nothing)
end

const MONTH_ABBREVIATIONS = Dict("jan" => 1, "feb" => 2, "mar" => 3, "apr" => 4, "may" => 5, "jun" => 6, "jul" => 7, "aug" => 8,
    "sep" => 9, "sept" => 9, "oct" => 10, "nov" => 11, "dec" => 12)
month_number(word) = (w = lowercase(word); haskey(MONTH_ABBREVIATIONS, w) ? MONTH_ABBREVIATIONS[w] :
    haskey(MONTH_ABBREVIATIONS, first(w, 3)) && lowercase(monthname(MONTH_ABBREVIATIONS[first(w, 3)])) == w ? MONTH_ABBREVIATIONS[first(w, 3)] : nothing)
const WEEKDAY_NUMBERS = Dict(lowercase(dayname(d)) => dayofweek(d) for d in Date(2024, 1, 1):Day(1):Date(2024, 1, 7))
window(status, a, b) = Dict("status" => status, "dates" => a == b ? [string(a)] : String[], "interval" => (a, b))

"""Claim date as an interval (first, last), from the date as written and the publication date.
Explicit and weekday dates keep their v2 resolution; nothing else is guessed."""
function resolve_date_v3(raw, publication; unstated_window_days=7)
    v2 = resolve_date_v2(raw, publication)
    length(v2["dates"]) == 1 && return merge(v2, Dict("interval" => (Date(only(v2["dates"])), Date(only(v2["dates"])))))
    length(v2["dates"]) > 1 && return merge(v2, Dict("dates" => String[], "interval" => (Date(minimum(v2["dates"])), Date(maximum(v2["dates"])))))
    isnothing(publication) && return merge(v2, Dict("interval" => nothing))
    pub = Date(first(publication, 10))
    isnothing(raw) && return window("unstated_date_publication_window", pub - Day(unstated_window_days), pub)
    text = lowercase(strip(raw))
    occursin(r"^(?:(?:early|late|mid-?)\s*)?(?:this\s+)?(?:morning|afternoon|midafternoon|evening|night|overnight|tonight)$", text) &&
        return window("time_of_day_only_publication_window", pub - Day(unstated_window_days), pub)
    text == "today" && return window("today_publication_date", pub, pub)
    text == "yesterday" && return window("yesterday_publication_date", pub - Day(1), pub - Day(1))
    text == "this week" && return window("this_week_window", pub - Day(6), pub)
    text == "last week" && return window("last_week_window", pub - Day(14), pub - Day(1))
    text == "this month" && return window("this_month_window", firstdayofmonth(pub), pub)
    text == "last month" && (m = firstdayofmonth(pub) - Month(1); return window("last_month_window", m, lastdayofmonth(m)))
    text == "last weekend" && (sunday = pub - Day(mod(dayofweek(pub) - 7, 7) == 0 ? 7 : mod(dayofweek(pub) - 7, 7)); return window("last_weekend_window", sunday - Day(1), sunday))
    last_day = match(r"^last\s+(monday|tuesday|wednesday|thursday|friday|saturday|sunday)$", text)
    if !isnothing(last_day)
        back = mod(dayofweek(pub) - WEEKDAY_NUMBERS[last_day[1]], 7); back = back == 0 ? 7 : back
        return window("last_weekday_before_publication", pub - Day(back), pub - Day(back))
    end
    month_day = match(r"^([a-z]+)\.?\s+(\d{1,2})(?:st|nd|rd|th)?$", text)
    if !isnothing(month_day) && !isnothing(month_number(month_day[1]))
        date = try Date(year(pub), month_number(month_day[1]), parse(Int, month_day[2])) catch; nothing end
        if !isnothing(date)
            date > pub + Day(1) && (date -= Year(1))
            return window("month_day_publication_year", date, date)
        end
    end
    if !isnothing(month_number(text))
        start = Date(year(pub), month_number(text), 1); start > pub && (start -= Year(1))
        return window("month_publication_year", start, min(lastdayofmonth(start), pub))
    end
    merge(v2, Dict("interval" => nothing))
end

function propose_episodes_v3(record, frames, gazetteer, publication=nothing; post_end_days=30, county_mentions=false, date_rules="v2", unstated_window_days=7, capitalised_places=false, date_resolver=nothing, proper_noun_boundaries=false, regions=nothing)
    resolution = !isnothing(date_resolver) ? date_resolver(record["date"]["as_written"], publication) :
        date_rules == "v3" ? resolve_date_v3(record["date"]["as_written"], publication; unstated_window_days) :
        resolve_date_v2(record["date"]["as_written"], publication)
    dates = resolution["dates"]; place = record["place"]["as_written"]
    places = gazetteer_places(place, gazetteer; county_mentions, capitalised_places, proper_noun_boundaries, regions)
    interval = (date_rules == "v3" || !isnothing(date_resolver)) ? resolution["interval"] : length(dates) == 1 ? (Date(only(dates)), Date(only(dates))) : nothing
    if isnothing(interval) || isnothing(place)
        return Dict("status" => "unresolved_place_or_date", "date_resolution" => resolution, "census_places" => places,
            "proposals" => Any[], "confirmed_links" => 0, "damage_values_used" => false)
    end
    first_date, last_date = interval; date = last_date; by_episode = Dict{String,Vector{Dict{String,Any}}}()
    for frame in frames
        frame["partition"] == "development" || continue
        begin_date = Date(frame["begin_date"]); end_date = Date(frame["end_date"])
        (last_date >= begin_date && first_date <= end_date + Day(post_end_days)) || continue
        relation, via = place_relation(place, frame, places)
        isnothing(relation) && continue
        after = Dates.value(first_date - end_date)
        push!(get!(by_episode, frame["episode_id"], Dict{String,Any}[]), merge(frame, Dict{String,Any}(
            "place_relation" => relation, "census_place" => via,
            "date_relation" => after > 0 ? "claim_date_after_reference_end" : "claim_date_inside_reference_interval",
            "claim_days_after_reference_end" => max(after, 0))))
    end
    proposals = [Dict("episode_id" => e, "source_rows" => by_episode[e], "status" => "date_place_proposal_scope_and_evidence_unconfirmed")
                 for e in sort(collect(keys(by_episode)))]
    Dict("status" => isempty(proposals) ? "no_compatible_date_place_proposal_not_proof_of_unrecorded_damage" :
            length(proposals) == 1 ? "one_candidate_episode_not_confirmed" : "multiple_candidate_episodes_not_confirmed",
        "date_resolution" => resolution, "census_places" => places, "proposals" => proposals,
        "confirmed_links" => 0, "damage_values_used" => false,
        "publication_lag_from_claim_date_days" => isnothing(publication) ? nothing : Dates.value(Date(first(publication, 10)) - date))
end
end
