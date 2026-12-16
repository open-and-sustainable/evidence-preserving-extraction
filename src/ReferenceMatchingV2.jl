module ReferenceMatchingV2
using Dates
export resolve_date_v2, reference_frame, propose_episodes, publication_lag_context
const WEEKDAYS=Dict(zip(["monday","tuesday","wednesday","thursday","friday","saturday","sunday"],1:7))
const MONTHS=Dict(lowercase(monthname(Date(2000,m,1)))=>m for m in 1:12)
normalise(text)=strip(replace(lowercase(text),r"[^a-z0-9]+"=>" "))
lag_bucket(days)=days<0 ? "before_event" : days<=1 ? "days_0_1" : days<=7 ? "days_2_7" : days<=30 ? "days_8_30" : "days_31_plus"
function publication_lag_context(publication,reference_begin)
    isnothing(publication) && return Dict("status"=>"unresolved","buckets"=>["unresolved"])
    lag=Dates.value(Date(first(publication,10))-Date(reference_begin))
    buckets=sort(unique(lag_bucket.(lag-1:lag+1)))
    Dict("days_from_reference_start_as_supplied"=>lag,"possible_days_with_source_one_day_flag"=>collect(lag-1:lag+1),
        "buckets"=>buckets,"status"=>length(buckets)==1 ? "bucket_stable_to_source_one_day_flag" : "bucket_ambiguous_under_source_one_day_flag",
        "timezone_conversion_performed"=>false,"publication_timestamp_as_supplied"=>publication)
end
function resolve_date_v2(raw,publication=nothing)
    isnothing(raw) && return Dict("status"=>"missing_date","dates"=>String[])
    text=strip(raw)
    explicit=tryparse(Date,text,dateformat"yyyy-mm-dd")
    if occursin(r"^\d{4}-\d{2}-\d{2}$",text) && !isnothing(explicit)
        return Dict("status"=>"explicit_date","dates"=>[string(explicit)])
    end
    full=match(r"^([A-Za-z]+)\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(\d{4})$",text)
    if !isnothing(full) && haskey(MONTHS,lowercase(full[1]))
        date=try Date(parse(Int,full[3]),MONTHS[lowercase(full[1])],parse(Int,full[2])) catch; nothing end
        isnothing(date) || return Dict("status"=>"explicit_date","dates"=>[string(date)])
    end
    weekday=match(r"^(?:(?:early|late)\s+)?(Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)(?:\s+(?:morning|afternoon|evening|night))?$"i,text)
    if !isnothing(weekday) && !isnothing(publication)
        day=WEEKDAYS[lowercase(weekday[1])]; date=Date(first(publication,10))
        dates=sort(unique(string(d-Day(mod(dayofweek(d)-day,7))) for d in date-Day(1):Day(1):date+Day(1)))
        return Dict("status"=>length(dates)==1 ? "past_weekday_stable_to_publication_one_day_flag" : "ambiguous_weekday_at_publication_boundary","dates"=>dates)
    end
    Dict("status"=>"unresolved_date_expression","dates"=>String[])
end
function reference_frame(reference)
    raw=reference["raw"]
    Dict("episode_id"=>reference["episode_id"],"event_id"=>reference["event_id"],"partition"=>reference["partition"],
        "begin_date"=>reference["begin_date"],"end_date"=>reference["end_date"],"administrative_type"=>reference["administrative_type"],
        "timezone_as_reported"=>get(reference,"timezone_as_reported","unspecified"),
        "administrative_name"=>reference["administrative_name_as_reported"],
        "begin_location"=>get(raw,"BEGIN_LOCATION",nothing),"end_location"=>get(raw,"END_LOCATION",nothing))
end
function location_relation(place,reference)
    isnothing(place) && return nothing
    text=" "*normalise(place)*" "; name=normalise(reference["administrative_name"])
    isempty(name) && return nothing
    if reference["administrative_type"]=="C" && occursin(" "*name*" county ",text)
        return normalise(place)==name*" county" ? "literal_county_name_extent_unverified" : "county_named_within_more_local_claim"
    end
    if reference["administrative_type"]=="Z" && normalise(place)==name
        return "literal_zone_name_extent_unverified"
    end
    for key in ("begin_location","end_location")
        loc=reference[key]
        if !isnothing(loc) && !isempty(normalise(loc)) && occursin(" "*normalise(loc)*" ",text)
            return "literal_source_location_extent_unverified"
        end
    end
    # Literal county-name overlap proposes zones but never equates their extent.
    if reference["administrative_type"]=="Z"
        county=match(r"^(.+?) county(?: |$)",strip(text))
        if !isnothing(county) && occursin(" "*county[1]*" county "," "*name*" ")
            return "county_name_overlaps_zone_requires_crosswalk"
        end
    end
    nothing
end
function propose_episodes(record,frames,publication=nothing)
    resolution=resolve_date_v2(record["date"]["as_written"],publication)
    dates=resolution["dates"]
    if length(dates)!=1 || isnothing(record["place"]["as_written"])
        return Dict("status"=>"unresolved_place_or_date","date_resolution"=>resolution,"proposals"=>Any[],"confirmed_links"=>0,"damage_values_used"=>false)
    end
    date=only(dates); by_episode=Dict{String,Vector{Dict{String,Any}}}()
    for frame in frames
        frame["partition"]=="development" || continue
        frame["begin_date"]<=date<=frame["end_date"] || continue
        relation=location_relation(record["place"]["as_written"],frame)
        isnothing(relation) && continue
        push!(get!(by_episode,frame["episode_id"],Dict{String,Any}[]),merge(frame,Dict("place_relation"=>relation)))
    end
    proposals=[Dict("episode_id"=>episode,"source_rows"=>by_episode[episode],"status"=>"date_place_proposal_scope_and_evidence_unconfirmed") for episode in sort(collect(keys(by_episode)))]
    Dict("status"=>isempty(proposals) ? "no_compatible_date_place_proposal_not_proof_of_unrecorded_damage" : length(proposals)==1 ? "one_candidate_episode_not_confirmed" : "multiple_candidate_episodes_not_confirmed",
        "date_resolution"=>resolution,"proposals"=>proposals,"confirmed_links"=>0,"damage_values_used"=>false,
        "publication_lag_from_claim_date_days"=>isnothing(publication) ? nothing : Dates.value(Date(first(publication,10))-Date(date)))
end
end
