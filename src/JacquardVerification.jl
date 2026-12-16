module JacquardVerification

using JSON, Jacquard, SHA, TOML

export load_verification, verify_response, comparison_status, digest, read_pinned

digest(path) = bytes2hex(open(sha256, path))

function read_pinned(root, entry)
    path = realpath(joinpath(root, entry["path"]))
    rel = relpath(path, root)
    startswith(rel, "../") && error("Artifact outside data root: $path")
    content = read(path, String)
    ncodeunits(content) == entry["bytes"] && bytes2hex(sha256(content)) == entry["sha256"] ||
        error("Artifact checksum mismatch: $path")
    content
end

function load_verification(repo, path)
    config = TOML.parsefile(joinpath(repo, path))
    environment = joinpath(repo, config["environment"], "Manifest.toml")
    pinned = only(TOML.parsefile(environment)["deps"]["Jacquard"])
    pkgversion(Jacquard) == VersionNumber(config["jacquard_version"]) || error("Jacquard version differs from verification configuration")
    pinned["repo-rev"] == config["jacquard_revision"] || error("Jacquard revision differs from verification configuration")
    library = get(ENV, "JACQUARD_LIBRARY_PATH", joinpath(pkgdir(Jacquard), "deps", "lib", Jacquard.native_name()))
    library_digest = digest(library)
    if Sys.islinux() && Sys.ARCH == :x86_64
        library_digest == config["linux_amd64_library_sha256"] || error("Jacquard native library differs from the pinned Linux release")
    end
    contracts = Dict{String,Any}()
    for (name, relative) in config["schemas"]
        schema = JSON.parse(read(joinpath(repo, relative), String))
        properties = schema["definitions"]["record"]["properties"]
        fields = config["contract"]["fields"]
        covered = Set(first(split(path, '/')) for path in keys(fields))
        issubset(keys(properties), covered) || error("Schema $name has a field without a verification rule")
        claims = [merge(fields[path], Dict("path" => "#/records/*/$path")) for path in sort!(collect(keys(fields)))
            if haskey(properties, first(split(path, '/')))]
        contracts[name] = Dict("id" => config["version"] * "/" * name,
            "schema" => schema, "language_table" => config["contract"]["language_table"], "claims" => claims,
            "record_rules" => [Dict("path" => "#/records/*", "any_evidence" => config["contract"]["record_evidence"])])
    end
    (; config, contracts, library_digest)
end

function source_text(request, config)
    messages = request["messages"]
    length(messages) == 2 && [m["role"] for m in messages] == ["system", "user"] ||
        error("Expected one Extraction protocol and one Source text message")
    message = messages[2]["content"]
    prefix, suffix = config["source_text"]["prefix"], config["source_text"]["suffix"]
    startswith(message, prefix) && endswith(message, suffix) &&
        ncodeunits(message) >= ncodeunits(prefix) + ncodeunits(suffix) || error("Unexpected Source text wrapper")
    String(SubString(message, ncodeunits(prefix) + 1, prevind(message, ncodeunits(message) - ncodeunits(suffix) + 1)))
end

function verify_response(verification, document_id, request_json, response_json)
    request = JSON.parse(request_json)
    format = request["response_format"]["json_schema"]
    contract = verification.contracts[format["name"]]
    contract["schema"] == format["schema"] || error("Saved request schema differs from the configured schema for $document_id")
    text = source_text(request, verification.config)
    result = Dict{String,Any}("document_id" => document_id, "model" => request["model"], "schema" => format["name"],
        "source_text_sha256" => bytes2hex(sha256(text)), "extraction_protocol_sha256" => bytes2hex(sha256(request["messages"][1]["content"])))
    response = try
        JSON.parse(response_json)
    catch error
        error isa ArgumentError || rethrow()
        nothing
    end
    choices = response isa AbstractDict ? get(response, "choices", nothing) : nothing
    if !(choices isa AbstractVector && length(choices) == 1 && only(choices) isa AbstractDict)
        result["status"] = "missing_or_invalid_provider_response"
        return result
    end
    choice = only(choices)
    finish = get(choice, "finish_reason", nothing)
    result["finish_reason"] = finish
    if finish != "stop"
        result["status"] = finish == "length" ? "output_cut_off" : "incomplete_response"
        return result
    end
    message = get(choice, "message", nothing)
    content = message isa AbstractDict ? get(message, "content", nothing) : nothing
    if !(content isa AbstractString && !isempty(strip(content)))
        result["status"] = "missing_extraction_content"
        return result
    end
    output = try
        JSON.parse(content)
    catch error
        error isa ArgumentError || rethrow()
        result["status"] = "invalid_extraction_json"
        return result
    end
    report = Jacquard.check(Dict("document" => Dict("document_id" => document_id,
        "text" => text, "language" => verification.config["language"]),
        "extraction" => output, "contract" => contract))
    result["report"] = report
    if report["format"]["schema_valid"]
        result["verification_identity"] = map(output["records"]) do record
            identity = Dict{String,Any}("place_as_written" => record["place"]["as_written"],
                "date_as_written" => record["date"]["as_written"])
            for field in ("deaths", "injuries", "damage_direct")
                value_key = field == "damage_direct" ? "amount_as_written" : "value"
                identity[field * "_claim"] = record[field][value_key]
                identity[field * "_qualification"] = record[field]["qualification"]
            end
            identity["absent_fields"] = [field for field in ("deaths", "injuries", "damage_direct")
                if all(isnothing, values(record[field]))]
            identity
        end
    end
    result["status"] = report["format"]["valid"] ? "valid" : "has_findings"
    result
end

function verify_record_identity(row, result, index)
    source = get(result, "verification_identity", nothing)
    isnothing(source) && return
    1 <= index <= length(source) || error("Missing source record for comparison: $(row["document_id"]) record $index")
    for (key, value) in source[index]
        key == "absent_fields" && continue
        isequal(get(row, key, nothing), isnothing(value) ? nothing : string(value)) ||
            error("Saved comparison differs from saved extraction: $(row["document_id"]) record $index $key")
    end
end

function comparison_status(result, index, field, prior_outcome)
    report = get(result, "report", nothing)
    isnothing(report) && return "verification_unavailable"
    report["format"]["schema_valid"] || return "schema_failed"
    path = "#/records/$(index-1)/$field"
    claims = filter(c -> c["path"] == path, report["claims"])
    isempty(claims) && error("Comparison record not found in verification report: $path")
    claim = only(claims)
    record_path = "#/records/$(index-1)"
    if any(i -> i["path"] == record_path || i["path"] == path || startswith(i["path"], path * "/"), report["format"]["issues"])
        return "evidence_failed"
    end
    field in result["verification_identity"][index]["absent_fields"] && return "claim_absent"
    claim["status"] == "not_checked" && get(claim, "reason", "") == "unquantified" && return "unquantified_claim"
    claim["status"] == "supported" || return "evidence_failed"
    field == "damage_direct" && get(claim, "amount_parse_state", "") != "parsed" && return "monetary_value_unparsed"
    context_fields = ("place", "date", "event", "hazard")
    if any(context_fields) do key
        prefix = "$record_path/$key"
        any(i -> i["path"] == prefix || startswith(i["path"], prefix * "/"), report["format"]["issues"])
    end
        return "link_evidence_failed"
    end
    prior_outcome == "evidence_failed" && return "review_previous_evidence_failure"
    "evidence_supported"
end

end
