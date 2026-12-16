"""
Scope-aware money comparison (money-scope-v1): what a dollar claim covers, from the claim's own
scope_as_written and resolved place only, and the matching comparison with NOAA. No NOAA value
is used to classify a claim; NOAA values enter only as the reference compared against.
"""
module MoneyScope
using TOML
using ..ReferenceMatchingV2: normalise
export load_money_scope, asset_scope, claim_extent, row_counties, extent_relation, comparison_class, target_value, scoped_outcome, breakdown_components

function load_money_scope(path)
    config = TOML.parsefile(path)
    for key in ("example_markers", "crop_terms", "commodity_terms", "property_terms", "whole_property_phrases", "property_part_terms")
        config[key] = [normalise(t) for t in config[key]]
    end
    config
end

has_term(text, terms) = any(t -> occursin(" " * t * " ", text), terms)

"""(target, part) of a scope as written: target is "crops", "property" or "both"; part is true when it covers part of that target."""
function asset_scope(scope, config)
    isnothing(scope) && return ("both", false)
    text = " " * normalise(scope) * " "
    for marker in config["example_markers"]
        at = findfirst(" " * marker * " ", text)
        isnothing(at) || (text = text[1:first(at)])
    end
    crops_any = has_term(text, config["crop_terms"]); commodity = has_term(text, config["commodity_terms"])
    stripped = text
    for t in config["property_part_terms"]; stripped = replace(stripped, " " * t * " " => "  "); end
    property_whole = has_term(text, config["whole_property_phrases"]) || has_term(stripped, config["property_terms"])
    property_part = has_term(text, config["property_part_terms"])
    crops = crops_any || commodity; property = property_whole || property_part
    target = crops && !property ? "crops" : property && !crops ? "property" : "both"
    # A commodity before the first crop word narrows it ("citrus crop"); after it, it is added ("crops and nursery stock").
    crops_part = commodity && !(crops_any && first_at(text, config["crop_terms"]) < first_at(text, config["commodity_terms"]))
    # A whole-property phrase ("other property", "public and private property") makes the claim whole.
    part = !property_whole && ((crops && crops_part) || (property && property_part))
    (target, part)
end

first_at(text, terms) = minimum((r = findfirst(" " * t * " ", text); isnothing(r) ? typemax(Int) : first(r)) for t in terms)

county_mention(name) = startswith(name, "county:") || endswith(name, " county") || endswith(name, " counties")

"""(level, counties) of a claim place from the linking's resolved places: level is "county", "sub_county", "region" or "unknown"."""
function claim_extent(places)
    specific = filter(p -> !get(p, "region", false), places)
    if !isempty(specific)
        counties = Set{String}(c for p in specific for c in p["counties"])
        return (any(p -> county_mention(p["place_name"]), specific) ? "county" : "sub_county", counties)
    end
    isempty(places) && return ("unknown", Set{String}())
    ("region", Set{String}(c for p in places for c in p["counties"]))
end

"""Counties of one NOAA row: the county itself, or a forecast zone's narrative counties, else its zone counties; nothing when unknown."""
function row_counties(row)
    row["administrative_type"] == "C" && return Set([normalise(row["administrative_name"])])
    for key in ("narrative_counties", "zone_counties")
        haskey(row, key) && !isempty(row[key]) && return Set{String}(row[key])
    end
    nothing
end

function extent_relation(claim_counties, rows)
    isempty(claim_counties) && return "unknown"
    per_row = row_counties.(rows)
    any(isnothing, per_row) && return "unknown"
    reference = union(Set{String}(), per_row...)
    claim_counties == reference ? "same" : issubset(claim_counties, reference) ? "narrower" :
        issubset(reference, claim_counties) ? "wider" : "overlapping"
end

function comparison_class(part, extent, component)
    extent == "overlapping" && return "overlapping"
    extent == "wider" && return part || component ? "wider_part" : "wider"
    (part || component || extent == "narrower") && return "part"
    extent == "unknown" ? "whole_extent_unknown" : "whole"
end

"""Target part of a normalised reference: property, crops, or their sum (reported values only)."""
function target_value(normalized, target)
    axes = target == "property" ? ("damage_property_usd_cents",) : target == "crops" ? ("damage_crops_usd_cents",) :
        ("damage_property_usd_cents", "damage_crops_usd_cents")
    reported = [normalized[a]["value"] for a in axes if normalized[a]["status"] == "reported"]
    isempty(reported) ? nothing : sum(reported)
end

ratio_class(r) = abs(r - 1) <= 0.1 ? "within_10_percent" : 0.5 <= r <= 2 ? "within_factor_2" : r < 0.5 ? "below_half_reference" : "above_double_reference"

"""Outcome for a parsed claim (cents) of a comparison class against its reference value, and the ratio."""
function scoped_outcome(class, cents, reference)
    class == "overlapping" && return ("overlapping:not_compared", nothing)
    isnothing(reference) && return (class * ":reference_missing", nothing)
    reference == 0 && return (class * (cents == 0 ? ":equal" : ":reference_zero"), nothing)
    ratio = cents / reference
    class in ("part", "wider_part") && return (class * (cents <= reference ? ":within_reference" : ":exceeds_reference"), ratio)
    (class * ":" * ratio_class(ratio), ratio)
end

"""Indices of breakdown components among the amounts of one document and one set of reference rows:
the amounts other than the largest, when there are at least `minimum` of them and they sum to at most tolerance x the largest."""
function breakdown_components(amounts; tolerance=1.05, minimum=2)
    length(amounts) < minimum + 1 && return Int[]
    largest = argmax(amounts)
    others = [i for i in eachindex(amounts) if i != largest]
    sum(amounts[others]) <= tolerance * amounts[largest] ? others : Int[]
end
end
