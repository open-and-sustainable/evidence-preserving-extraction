"""
Evaluation-side evidence check (evidence-checks-v1): does a compared claim's numeric quote support its value?
The frozen literal check (ExtractionContract.literal_counts) runs first and is not changed; this layer only
adds counts a quote states without a numeral (wider explicit zeros, indefinite persons). Reads no reference data.
"""
module EvidenceChecks
using TOML
using ..ExtractionContract: literal_counts
export load_evidence_checks, implied_counts, evidence_status

function load_evidence_checks(path)
    config = TOML.parsefile(path)
    config["zero_regex"] = Dict(f => [Regex(p, "i") for p in ps] for (f, ps) in config["zero_patterns"])
    config["word_regex"] = Dict(f => Regex(p, "i") for (f, p) in config["field_words"])
    nouns = join(config["person_nouns"], "|")
    config["person_regex"] = Regex("\\b(?:a|an|one)\\s+(?:[\\w'’-]+\\s+){0,4}?(?:$nouns)\\b", "i")
    config
end

"""Counts a quote states without a numeral: explicit zeros, and indefinite persons next to a death or injury word."""
function implied_counts(evidence, field, config)
    counts = Set{BigInt}()
    any(r -> occursin(r, evidence), config["zero_regex"][field]) && push!(counts, big(0))
    persons = length(collect(eachmatch(config["person_regex"], evidence)))
    if persons > 0 && occursin(config["word_regex"][field], evidence)
        push!(counts, big(1)); push!(counts, big(persons))
    end
    counts
end

"""Evidence status of one claim of a field against the document text:
"not_checked" (missing or unquantified claim), "supported", "quote_not_in_text" or "value_not_in_quote"."""
function evidence_status(claim, field, text, config)
    evidence = claim["evidence"]
    if field == "damage_direct"
        amount = claim["amount_as_written"]
        (isnothing(evidence) || isnothing(amount)) && return "not_checked"
        occursin(evidence, text) || return "quote_not_in_text"
        return occursin(amount, evidence) ? "supported" : "value_not_in_quote"
    end
    value = claim["value"]
    (isnothing(evidence) || isnothing(value)) && return "not_checked"
    occursin(evidence, text) || return "quote_not_in_text"
    numbers = union(literal_counts(evidence, field), implied_counts(evidence, field, config))
    all(v -> isnothing(v) || big(v) in numbers, (value, claim["upper_value"])) ? "supported" : "value_not_in_quote"
end
end
