module ReferenceFrames
using Dates
export resolve_date, candidate_frame
const WEEKDAYS=Dict(lowercase(dayname(Date(2026,11,2)+Day(i)))=>i+1 for i in 0:6)
normalise(text)=strip(replace(lowercase(text),r"[^a-z0-9]+"=>" "))

"""Resolve only full ISO dates and standalone past weekdays stable to publication ±1 day."""
function resolve_date(raw, publication=nothing)
    isnothing(raw) && return Dict("status"=>"missing_date","dates"=>String[])
    text=strip(raw)
    if occursin(r"^\d{4}-\d{2}-\d{2}$",text)
        date=tryparse(Date,text)
        isnothing(date) || return Dict("status"=>"explicit_date","dates"=>[string(date)])
    end
    weekday=get(WEEKDAYS,lowercase(text),nothing)
    if !isnothing(weekday) && !isnothing(publication)
        date=Date(first(publication,10))
        candidates=sort(unique(string(d-Day(mod(dayofweek(d)-weekday,7))) for d in date-Day(1):Day(1):date+Day(1)))
        return Dict("status"=>length(candidates)==1 ? "past_weekday_stable_to_publication_one_day_flag" : "ambiguous_weekday_at_publication_boundary","dates"=>candidates)
    end
    Dict("status"=>"unresolved_date_expression","dates"=>String[])
end

"""Date/admin screening only; it cannot establish impact scope or evidence support."""
function candidate_frame(record,reference,publication=nothing)
    date=resolve_date(record["date"]["as_written"],publication)
    candidates=date["dates"]
    date_status=length(candidates)==1 ? (reference["begin_date"]<=only(candidates)<=reference["end_date"] ? "inside_source_row_interval" : "outside_source_row_interval") : date["status"]
    raw_date=record["date"]["as_written"]
    if !isnothing(raw_date) && occursin(r"^\d{4}$",strip(raw_date))
        yr=parse(Int,strip(raw_date))
        year(Date(reference["begin_date"]))<=yr<=year(Date(reference["end_date"])) || (date_status="outside_source_row_year")
    end
    place=record["place"]["as_written"]
    explicit_county=!isnothing(place) && occursin(r"\bcounty\b"i,place)
    place_status=isnothing(place) ? "missing_place" :
        explicit_county && reference["administrative_type"]=="Z" ? "county_claim_requires_zone_crosswalk_and_extent_check" :
        explicit_county && reference["administrative_type"]=="C" && normalise(replace(place,r"\bcounty\b"i=>""))==normalise(reference["administrative_name_as_reported"]) ? "literal_county_name_agrees_extent_still_requires_check" : "unresolved_place_or_extent"
    Dict("date_resolution"=>date,"date_screen"=>date_status,"administrative_screen"=>place_status,
        "numeric_values_used_for_linking"=>false,"confirmed_link"=>false,
        "publication_lag_days"=>isnothing(publication) || length(candidates)!=1 ? nothing : Dates.value(Date(first(publication,10))-Date(only(candidates))))
end
end
