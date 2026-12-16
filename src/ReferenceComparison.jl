module ReferenceComparison
# Field comparison of one extracted claim against one linked NOAA row. The
# article's claim is compared as asserted; a lower count than the closed record
# is reported as below_reference (often publication lag), not as an error.
# Monetary tolerance is unset, so money is reported as a ratio class only.
export compare_count, parse_usd_cents, compare_money, lag_bucket

lag_bucket(days) = isnothing(days) ? "unresolved" : days < 0 ? "before_event" : days <= 1 ? "days_0_1" : days <= 7 ? "days_2_7" : days <= 30 ? "days_8_30" : "days_31_plus"

function compare_count(claim, reference)
    reference["status"] == "reported" || return "reference_missing"
    q = claim["qualification"]; v = claim["value"]; u = claim["upper_value"]; r = reference["value"]
    isnothing(q) && return "claim_absent"
    q == "unquantified" && return "unquantified_claim"
    isnothing(v) && return "invalid_claim"
    q in ("exact", "approximate") && return (q == "approximate" ? "approximate_" : "") * (v == r ? "equal" : v < r ? "below_reference" : "above_reference")
    compatible = q == "at_least" ? r >= v : q == "more_than" ? r > v : q == "at_most" ? r <= v : q == "less_than" ? r < v :
        q == "range" && !isnothing(u) ? v <= r <= u : nothing
    isnothing(compatible) ? "invalid_claim" : compatible ? "bound_compatible" : "bound_incompatible"
end

const MULTIPLIER = Dict("thousand" => 1e3, "k" => 1e3, "million" => 1e6, "m" => 1e6, "mln" => 1e6,
    "billion" => 1e9, "b" => 1e9, "bn" => 1e9)

"""US dollars stated as one number (with optional thousand/million/billion, also hyphenated as in
"\$20-million"); nothing for ranges, other currencies or counts."""
function parse_usd_cents(amount, currency)
    isnothing(amount) && return nothing
    text = lowercase(amount * " " * something(currency, ""))
    occursin(r"\$|\bdollars?\b|\busd\b", text) || return nothing
    occursin(r"€|£|¥|\beuros?\b|\bpounds?\b|\byen\b|\bpesos?\b", text) && return nothing
    numbers = collect(eachmatch(r"(\d[\d,]*(?:\.\d+)?)(?:\s*-?\s*(thousand|million|billion|mln|bn|k|m|b))?\b", lowercase(amount)))
    length(numbers) == 1 || return nothing
    m = only(numbers)
    value = parse(Float64, replace(m[1], "," => "")) * (isnothing(m[2]) ? 1.0 : MULTIPLIER[m[2]])
    round(Int, value * 100)
end

function compare_money(claim, property, crops)
    claim["qualification"] in (nothing,) && return ("claim_absent", nothing)
    claim["qualification"] == "unquantified" && return ("unquantified_claim", nothing)
    cents = parse_usd_cents(claim["amount_as_written"], claim["currency_as_written"])
    isnothing(cents) && return ("not_a_single_usd_amount", nothing)
    reported = [x["value"] for x in (property, crops) if x["status"] == "reported"]
    isempty(reported) && return ("reference_missing", nothing)
    reference = sum(reported)
    reference == 0 && return (cents == 0 ? "equal" : "reference_zero", nothing)
    ratio = cents / reference
    (abs(ratio - 1) <= 0.1 ? "within_10_percent" : 0.5 <= ratio <= 2 ? "within_factor_2" : ratio < 0.5 ? "below_half_reference" : "above_double_reference", ratio)
end
end
