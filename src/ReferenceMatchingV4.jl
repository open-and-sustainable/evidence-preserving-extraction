module ReferenceMatchingV4

using Dates
using ..ReferenceMatchingV3: gazetteer_places, place_relation

export propose_episodes_v4

"""Propose by place and date within the specified partition. Frames carry no damage values."""
function propose_episodes_v4(record, frames, gazetteer, publication; partition, date_resolver,
        post_end_days, county_mentions, capitalised_places, proper_noun_boundaries, regions)
    partition in ("development", "evaluation") || throw(ArgumentError("Unknown comparison partition: $partition"))
    date = date_resolver(record["date"]["as_written"], publication)
    place = record["place"]["as_written"]
    places = gazetteer_places(place, gazetteer; county_mentions, capitalised_places, proper_noun_boundaries, regions)
    interval = date["interval"]
    grouped = Dict{String,Vector{Dict{String,Any}}}()
    if !isnothing(interval) && !isnothing(place)
        first_day, last_day = interval
        for frame in frames
            frame["partition"] == partition || continue
            start, finish = Date(frame["begin_date"]), Date(frame["end_date"])
            last_day >= start && first_day <= finish + Day(post_end_days) || continue
            relation, via = place_relation(place, frame, places)
            isnothing(relation) && continue
            after = max(0, Dates.value(first_day - finish))
            linked = merge(frame, Dict("place_relation" => relation, "census_place" => via,
                "date_relation" => after > 0 ? "claim_date_after_reference_end" : "claim_date_inside_reference_interval",
                "claim_days_after_reference_end" => after))
            push!(get!(grouped, frame["episode_id"], Dict{String,Any}[]), linked)
        end
    end
    proposals = [Dict("episode_id" => id, "source_rows" => grouped[id]) for id in sort!(collect(keys(grouped)))]
    Dict("partition" => partition, "date_resolution" => date, "census_places" => places,
        "proposals" => proposals, "confirmed_links" => 0, "damage_values_used" => false)
end

end
