module LinkRanking
# Orders v3 link candidates for review. Nothing is removed: every candidate is
# kept with its rank. Criteria, in order:
# 1. hazard: a hazard term in the claim's own evidence (else the article title)
#    is compatible with the NOAA event type; unknown when no term is found;
# 2. interval: the claim date lies inside the reference row's dates, rather
#    than after its end;
# 3. place: specificity of the place relation (configured).
# Optional (link-ranking-v2, when settings has [event_names] and narratives are
# given): a named event in the claim's evidence ("Grand Prix fire") equals the
# primary event name of the NOAA narrative. It ranks after hazard and before
# interval. Only the name is read from the narrative, never its values.
# Optional (link-ranking-v5): records of extraction-v2 carry the model's own
# event name as written and a hazard type from a closed list; these replace the
# English name pattern on evidence and the English hazard-term table, so the
# ranking no longer depends on the article's language. Older records fall back.
# Optional (link-ranking-v6, after_end_grace_days > 0): a claim date starting at
# most that many days after a row's end ("floods kill 2" dated the day after
# NOAA's event ended) ranks between inside and after-end; a unique top candidate
# at that level gets its own status and is compared, flagged as a grace link.
# Days after the end of a row are reported but not ranked. No damage or count
# values are used; ties stay ties.
export hazard_terms, event_names, rank_candidates

"""Hazard labels found in texts: label => compatible NOAA event types, from the configured table."""
function hazard_terms(texts, table)
    found = Dict{String,Vector{String}}()
    for text in texts, (label, entry) in table
        isnothing(text) && continue
        occursin(Regex(entry["pattern"], "i"), text) && (found[label] = entry["event_types"])
    end
    found
end

"""Event names in texts, in order of appearance, lower-cased, leading stopwords removed.
With `list_pattern` (link-ranking-v4), a coordinated list such as "the Cedar and Paradise fires"
yields every listed name, so a claim about several events names all of them."""
function event_names(texts, settings)
    pattern = Regex(settings["pattern"]); stop = Set(lowercase.(settings["leading_stopwords"]))
    names = String[]
    clean(raw) = (words = split(lowercase(raw)); while !isempty(words) && first(words) in stop; popfirst!(words); end; join(words, " "))
    for text in texts
        text = something(text, ""); found = Tuple{Int,Int,String}[]   # (match start, order within list, name)
        if haskey(settings, "list_pattern")
            for m in eachmatch(Regex(settings["list_pattern"]), text)
                for (i, part) in enumerate(split(m[1], r",\s*and\s+|,\s*|\s+and\s+")); push!(found, (m.offset, i, clean(part))); end
            end
        end
        for m in eachmatch(pattern, text); push!(found, (m.offsets[1], 0, clean(m[1]))); end
        for (_, _, name) in sort(found); isempty(name) || push!(names, name); end
    end
    unique(names)
end
same_name(a, b) = a == b || endswith(a, " " * b) || endswith(b, " " * a)

function record_hazards(record, title, table)
    evidence = [record[f]["evidence"] for f in ("place","date","deaths","injuries","damage_direct","loss_indirect")]
    from_claim = hazard_terms(evidence, table)
    isempty(from_claim) || return (from_claim, "claim_evidence")
    from_title = hazard_terms([title], table)
    isempty(from_title) || return (from_title, "article_title")
    (from_claim, "none_found")
end

"""Hazard of a record (link-ranking-v5): the model's own hazard type from the closed, language-neutral list
(extraction-v2) mapped to compatible reference event types; else the English term table on evidence and title."""
function claim_hazards(record, title, settings)
    hazard = get(record, "hazard", nothing)
    if haskey(settings, "hazard_types") && !isnothing(hazard) && !isnothing(hazard["type"])
        types = get(settings["hazard_types"], hazard["type"], String[])
        return (isempty(types) ? Dict{String,Vector{String}}() : Dict(hazard["type"] => types), "record_hazard_type")
    end
    record_hazards(record, title, settings["hazard_terms"])
end

"""Event names of a record (link-ranking-v5): the model's own event name as written (extraction-v2), reduced with
the same name patterns as narratives; else names found in the claim's evidence quotes."""
function claim_event_names(record, settings)
    event = get(record, "event", nothing)
    if get(settings, "use_record_event", false) && !isnothing(event) && !isnothing(event["as_written"])
        found = event_names([event["as_written"]], settings["event_names"])
        isempty(found) || return found
        words = split(lowercase(event["as_written"]))
        while !isempty(words) && first(words) in lowercase.(settings["event_names"]["leading_stopwords"]); popfirst!(words); end
        return isempty(words) ? String[] : [join(words, " ")]
    end
    event_names([record[f]["evidence"] for f in ("place","date","deaths","injuries","damage_direct","loss_indirect")], settings["event_names"])
end

function rank_candidates(proposal, record, title, event_types, settings; narratives=nothing)
    hazards, hazard_source = claim_hazards(record, title, settings)
    use_names = haskey(settings, "event_names") && !isnothing(narratives)
    claim_names = use_names ? claim_event_names(record, settings) : String[]
    compatible = Set(t for types in values(hazards) for t in types)
    specificity = settings["place_specificity"]
    candidates = map(proposal["proposals"]) do episode
        rows = episode["source_rows"]
        types = sort(unique([event_types[r["event_id"]] for r in rows]))
        hazard = isempty(compatible) ? "unknown" : any(t -> t in compatible, types) ? "compatible" : "incompatible"
        inside = any(r -> r["date_relation"] == "claim_date_inside_reference_interval", rows)
        grace = !inside && minimum(r["claim_days_after_reference_end"] for r in rows) <= get(settings, "after_end_grace_days", 0)
        level = inside ? 0 : grace ? 1 : 2
        place = maximum(get(specificity, r["place_relation"], 0) for r in rows)
        # Primary name: first event name in the event narrative, else in the episode narrative.
        primary = String[]
        if use_names
            for r in rows
                event_text, episode_text = narratives[r["event_id"]]
                found = event_names([event_text], settings["event_names"])
                isempty(found) && (found = event_names([episode_text], settings["event_names"]))
                isempty(found) || push!(primary, first(found))
            end
        end
        named = any(n -> any(p -> same_name(n, p), primary), claim_names)
        Dict{String,Any}("episode_id" => episode["episode_id"], "event_types" => types, "hazard" => hazard,
            "reference_event_names" => unique(primary), "name_match" => named,
            "interval" => inside ? "inside" : grace ? "after_end_within_grace" : "after_end", "place_specificity" => place,
            "min_days_after_end" => minimum(r["claim_days_after_reference_end"] for r in rows),
            "key" => (hazard == "incompatible" ? 1 : 0, named ? 0 : 1, level, -place))
    end
    sort!(candidates; by=c -> (c["key"], c["episode_id"]))
    for c in candidates
        c["rank"] = 1 + count(o -> o["key"] < c["key"], candidates)
    end
    top = filter(c -> c["rank"] == 1, candidates)
    status = isempty(top) ? "no_candidates" :
        first(top)["hazard"] == "incompatible" ? "no_hazard_compatible_candidate_not_confirmed" :
        length(top) > 1 ? "tied_top_candidates_not_confirmed" :
        only(top)["interval"] == "after_end" ? "unique_top_candidate_after_reference_end_not_confirmed" :
        only(top)["interval"] == "after_end_within_grace" ? "unique_top_candidate_within_grace_after_end_not_confirmed" :
        "unique_top_candidate_not_confirmed"
    for c in candidates; delete!(c, "key"); end
    Dict("status" => status, "hazard_terms" => sort(collect(keys(hazards))), "hazard_source" => hazard_source, "claim_event_names" => claim_names,
        "compatible_event_types" => sort(collect(compatible)),
        "candidates" => candidates, "top_episodes" => [c["episode_id"] for c in top],
        "candidates_removed" => 0, "confirmed_links" => 0, "damage_values_used" => false)
end
end
