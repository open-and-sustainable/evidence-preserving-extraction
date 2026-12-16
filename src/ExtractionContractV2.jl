module ExtractionContractV2
# Checks for the two fields added by extraction-v2 (event, hazard). Kept apart
# from ExtractionContract.jl, whose SHA-256 is part of the frozen baseline
# fingerprint (extraction-baseline-v1): the frozen validator stays byte-identical
# and runs first; these checks are added on top for v2 outputs only.
using ..ExtractionContract: validate_output
export validate_output_v2

function check_quote!(errors, evidence, text, path)
    isnothing(evidence) || isempty(strip(evidence)) ? (push!(errors, "$path: missing supporting quote"); false) :
        !occursin(evidence, text) ? (push!(errors, "$path: quote is not an exact substring of input text"); false) : true
end

"""Event: like place/date, a name as written inside an exact quote, or both null."""
function check_event!(errors, claim, text, path)
    value, evidence = claim["as_written"], claim["evidence"]
    if isnothing(value)
        isnothing(evidence) || push!(errors, "$path: missing text value must have null evidence")
    elseif isempty(strip(value))
        push!(errors, "$path: as_written text cannot be blank")
    elseif check_quote!(errors, evidence, text, path) && !occursin(value, evidence)
        push!(errors, "$path: as_written text does not occur in its supporting quote")
    end
end

"""Hazard: a stated hazard needs its word as written inside an exact quote; an unstated one is all null."""
function check_hazard!(errors, claim, text, path)
    if isnothing(claim["type"])
        (isnothing(claim["as_written"]) && isnothing(claim["evidence"])) || push!(errors, "$path: unstated hazard must have null as_written and evidence")
    elseif isnothing(claim["as_written"]) || isempty(strip(claim["as_written"]))
        push!(errors, "$path: hazard type needs the hazard word as written")
    elseif check_quote!(errors, claim["evidence"], text, path) && !occursin(claim["as_written"], claim["evidence"])
        push!(errors, "$path: hazard as_written does not occur in its supporting quote")
    end
end

"""Frozen v1 checks (schema of the given contract, target fields, evidence), then the event and hazard checks."""
function validate_output_v2(contract, output, text::AbstractString)
    errors = validate_output(contract, output, text)
    any(e -> startswith(e, "schema:"), errors) && return errors
    for (i, record) in enumerate(output["records"])
        prefix = "#/records/$(i-1)"
        check_event!(errors, record["event"], text, "$prefix/event")
        check_hazard!(errors, record["hazard"], text, "$prefix/hazard")
    end
    errors
end
end
