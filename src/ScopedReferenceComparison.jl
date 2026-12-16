module ScopedReferenceComparison

using ..ReferenceMatchingV2: normalise
using ..ReferenceComparison: compare_count

export review_reason, reviewed_rows, compare_reviewed, TARGET_FIELDS

const TARGET_FIELDS = ("deaths", "injuries", "damage_direct", "loss_indirect")

function review_reason(ranking, proposal, record)
    status = ranking["status"]
    if status == "no_candidates"
        unresolved = isnothing(proposal["date_resolution"]["interval"]) || isnothing(record["place"]["as_written"])
        return unresolved ? "unresolved_place_or_date" : "no_reference_candidate"
    end
    status == "no_hazard_compatible_candidate_not_confirmed" && return "hazard_conflict"
    status == "tied_top_candidates_not_confirmed" && return "unresolved_tied_episodes"
    status == "unique_top_candidate_after_reference_end_not_confirmed" && return "outside_comparison_date_window"
    id = only(ranking["top_episodes"])
    rows = only(p["source_rows"] for p in proposal["proposals"] if p["episode_id"] == id)
    length(rows) == 1 || return "unverified_multiple_rows"
    row = only(rows)
    row["administrative_type"] == "Z" && row["place_relation"] != "literal_zone_name_extent_unverified" && return "unverified_forecast_zone_extent"
    if row["administrative_type"] == "C" && row["place_relation"] == "literal_county_name_extent_unverified"
        county = normalise(row["administrative_name"])
        has_local_extent = any(p -> !isnothing(p) && !(normalise(p) in (county, county * " county")),
            (row["begin_location"], row["end_location"]))
        has_local_extent && return "county_claim_local_reference"
    end
    "scope_review_required"
end

"""Check a recorded human scope decision against the proposed rows before any values are read."""
function reviewed_rows(review, proposal, ranking; after_end_grace_days)
    review["decision"] == "comparable" || throw(ArgumentError("Expected a comparable decision"))
    for key in ("reviewer", "scope_basis")
        isempty(strip(review[key])) && throw(ArgumentError("Comparison review needs $key"))
    end
    requested = review["reference_event_ids"]
    isempty(requested) && throw(ArgumentError("Comparison review needs reference event IDs"))
    length(unique(requested)) == length(requested) || throw(ArgumentError("Repeated reference event ID"))
    candidates = Dict(r["event_id"] => r for p in proposal["proposals"] for r in p["source_rows"])
    all(id -> haskey(candidates, id), requested) || throw(ArgumentError("Review refers to a row outside the eligible partition or proposal"))
    rows = [candidates[id] for id in requested]
    all(r -> r["partition"] == proposal["partition"], rows) || throw(ArgumentError("Review crosses partitions"))
    all(r -> r["claim_days_after_reference_end"] <= after_end_grace_days, rows) ||
        throw(ArgumentError("A reviewed reference row falls outside the comparison date window"))
    episodes = Set(r["episode_id"] for r in rows)
    eligible = Set(c["episode_id"] for c in ranking["candidates"] if c["hazard"] != "incompatible" && c["interval"] in ("inside", "after_end_within_grace"))
    issubset(episodes, eligible) || throw(ArgumentError("Review requires date- and hazard-compatible episodes"))
    types = ranking["compatible_event_types"]
    isempty(types) || all(r -> r["event_type"] in types, rows) || throw(ArgumentError("A reviewed row has an incompatible event type"))
    if length(rows) > 1
        get(review, "complete_and_nonoverlapping", false) === true ||
            throw(ArgumentError("A sum requires a review of complete and nonoverlapping coverage"))
        eligible = Set(c["episode_id"] for c in ranking["candidates"] if c["hazard"] == "compatible" && c["interval"] in ("inside", "after_end_within_grace"))
        issubset(episodes, eligible) || throw(ArgumentError("A sum requires date- and hazard-compatible episodes"))
    end
    rows
end

function amount_result(cents, qualification, reference)
    qualification == "at_least" && return (reference >= cents ? "bound_compatible" : "bound_incompatible", nothing)
    qualification == "more_than" && return (reference > cents ? "bound_compatible" : "bound_incompatible", nothing)
    qualification == "at_most" && return (reference <= cents ? "bound_compatible" : "bound_incompatible", nothing)
    qualification == "less_than" && return (reference < cents ? "bound_compatible" : "bound_incompatible", nothing)
    qualification in ("exact", "approximate") || return ("unsupported_monetary_qualification", nothing)
    if reference == 0
        outcome = cents == 0 ? "equal" : "reference_zero"
        return (qualification == "approximate" ? "approximate_" * outcome : outcome, nothing)
    end
    ratio = big(cents) // big(reference)
    comparison = abs(ratio - 1) <= 1//10 ? "within_10_percent" : 1//2 <= ratio <= 2 ? "within_factor_2" :
        ratio < 1//2 ? "below_half_reference" : "above_double_reference"
    qualification == "approximate" && (comparison = "approximate_" * comparison)
    comparison, Float64(ratio)
end

"""Compare one reviewed field after deciding its scope. A missing component leaves the total unknown."""
function compare_reviewed(field, claim, finding, review, normalized_rows)
    field in ("deaths", "injuries", "damage_direct") || throw(ArgumentError("No numeric comparator for $field"))
    axes = if field == "damage_direct"
        target = review["asset_scope"]
        target in ("property", "crops", "property_and_crops") || throw(ArgumentError("Unknown monetary asset scope"))
        target == "property" ? ("damage_property_usd_cents",) : target == "crops" ? ("damage_crops_usd_cents",) :
            ("damage_property_usd_cents", "damage_crops_usd_cents")
    else
        causal = claim["causal_scope"]
        (field * "_" * (causal in ("direct", "indirect") ? causal : "total"),)
    end
    values_to_sum = [row[axis] for row in normalized_rows for axis in axes]
    isempty(values_to_sum) && throw(ArgumentError("A numeric comparison needs reference values"))
    all(v -> v["status"] == "reported", values_to_sum) || return (; outcome="reference_missing", reference=nothing, ratio=nothing)
    reference = sum(big(v["value"]) for v in values_to_sum)
    if field == "damage_direct"
        outcome, ratio = amount_result(finding["parsed_amount"]["value"], claim["qualification"], reference)
        return (; outcome, reference, ratio)
    end
    (; outcome=compare_count(claim, Dict("status" => "reported", "value" => reference)), reference, ratio=nothing)
end

end
