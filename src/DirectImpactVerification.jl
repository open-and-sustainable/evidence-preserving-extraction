module DirectImpactVerification

using Jacquard
include("JacquardVerification.jl")
using .JacquardVerification: load_verification, source_text

export direct_verifier, verify_direct_impact

function direct_verifier(repo, plan, schema)
    baseline = load_verification(repo, plan["verification_baseline"])
    mapping = plan["verification"]
    schema_id = mapping["schema_name"]
    checks = [Dict{String,Any}("path" => "#/records/*/$path", "kind" => "text") for path in mapping["text_paths"]]
    occurrence = mapping["occurrence_quote"]
    occurrence_path = first(split(occurrence, '/'))
    push!(checks, Dict("path" => "#/records/*/$occurrence_path", "kind" => "note",
        "parts" => Dict("kind" => "#/status", "evidence" => "#/" * last(split(occurrence, '/')))))
    push!(checks, Dict("path" => "#/records/*/" * mapping["measurements"], "kind" => "text"))
    identity = plan["version"] * "/" * schema_id
    contract = Dict("id" => identity, "language_table" => plan["language"], "schema" => schema, "claims" => checks)
    projected = Dict("id" => identity * "/quotes-and-amounts", "language_table" => plan["language"],
        "schema" => Dict("type" => "object"), "claims" => [
            Dict("path" => "#/quotes/*", "kind" => "text"), Dict("path" => "#/amounts/*", "kind" => "amount")])
    markers = Dict(key => Regex(pattern, "i") for (key, pattern) in mapping["qualification_markers"])
    (; baseline, mapping, schema_id, contract, projected, markers)
end

"""Resolve a configured record-relative path while retaining original JSON Pointers."""
function selected(value, parts, path)
    isempty(parts) && return [(path, value)]
    segment, rest = first(parts), @view parts[2:end]
    if segment == "*"
        return [(p, item) for (i, v) in enumerate(value) for (p, item) in selected(v, rest, "$path/$(i-1)")]
    end
    selected(value[segment], rest, "$path/$segment")
end

function verify_direct_impact(verifier, id, request, output)
    format = request["response_format"]["json_schema"]
    format["name"] == verifier.schema_id && format["schema"] == verifier.contract["schema"] || error("Request schema differs from verifier")
    text = source_text(request, verifier.baseline.config)
    document = Dict("document_id" => id, "text" => text, "language" => verifier.contract["language_table"])
    check(extraction, contract) = Jacquard.check(Dict("document" => document, "extraction" => extraction, "contract" => contract))
    primary = check(output, verifier.contract)
    result = Dict{String,Any}("primary" => primary, "status" => "schema_invalid")
    primary["format"]["schema_valid"] || return result

    quotes, amounts = Any[], Any[]
    quote_paths, amount_paths = String[], String[]
    findings = Dict{String,Any}[]
    for (i, record) in enumerate(output["records"])
        path = "#/records/$(i-1)"
        for (p, quote_text) in selected(record, split(verifier.mapping["attribution_quotes"], '/'), path)
            push!(quotes, Dict("as_written" => quote_text, "evidence" => quote_text))
            push!(quote_paths, p)
        end
        for (p, measurement) in selected(record, split(verifier.mapping["measurements"], '/'), path)
            unit = measurement["unit_as_written"]
            if unit !== nothing
                push!(quotes, Dict("as_written" => unit, "evidence" => measurement["evidence"]))
                push!(quote_paths, "$p/unit_as_written")
            end
            qualification = measurement["qualification"]
            if qualification != "exact" && !occursin(verifier.markers[qualification], measurement["evidence"])
                push!(findings, Dict("path" => "$p/qualification", "reason" => "qualification_cue_review"))
            end
            if qualification == "exact" && any(pat -> occursin(pat, measurement["as_written"]), values(verifier.markers))
                push!(findings, Dict("path" => "$p/qualification", "reason" => "exact_with_qualification_cue_review"))
            end
            if measurement["kind"] == "monetary_value" && qualification != "range"
                # The original qualification and span stay in the primary output.
                push!(amounts, Dict("amount_as_written" => measurement["as_written"], "currency_as_written" => unit,
                    "qualification" => qualification, "evidence" => measurement["evidence"]))
                push!(amount_paths, p)
            end
        end
    end
    extra = check(Dict("quotes" => quotes, "amounts" => amounts), verifier.projected)
    result["additional"] = extra
    result["original_paths"] = Dict("quotes" => quote_paths, "amounts" => amount_paths)
    result["findings"] = findings
    result["status"] = primary["format"]["valid"] && extra["format"]["valid"] && isempty(findings) ? "checked" : "review"
    result
end

end
