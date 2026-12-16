"""
Output policy v2 (output-policy-v2): rules fixed, numbers from the machine. A base cap for the first
pass, one escalation for answers that reach it (max_tokens = min(context room, time cap)), and a
resource-request entry for any answer or input the machine still cannot hold. Pure functions only;
reads no reference data.
"""
module OutputPolicyV2
using TOML
export load_output_policy_v2, admitted, seconds_per_output_token, escalation_cap, escalate_request,
    records_reached, resource_request, magnitude_counts

function load_output_policy_v2(path, request_policy)
    policy = TOML.parsefile(path)
    policy["base_output_tokens"] == request_policy["output_reserve_tokens"] ||
        error("The base cap differs from the frozen output reserve")
    policy["maximum_request_seconds"] > policy["prompt_allowance_seconds"] > 0 || error("Unusable time budget")
    policy["rate_safety_factor"] >= 1 || error("Rate safety factor below one")
    policy
end

room(request_policy, context, bound) = context - bound - request_policy["safety_margin_tokens"]

"""Whether a document runs on this machine: input bound plus the base cap plus the safety margin fit the served context."""
admitted(policy, request_policy, context, bound) = room(request_policy, context, bound) >= policy["base_output_tokens"]

"""The slowest wall seconds per output token among answers that generated exactly their max_tokens; nothing if there is none."""
function seconds_per_output_token(results)
    full = [r["wall_seconds"] / r["usage"]["completion_tokens"] for r in results
            if get(r, "finish_reason", nothing) == "length" && r["usage"]["completion_tokens"] == r["max_tokens"]]
    isempty(full) ? nothing : maximum(full)
end

"""(cap, limited_by): the context room or the time cap, whichever is smaller ("context" wins a tie)."""
function escalation_cap(policy, request_policy, context, bound, rate)
    by_context = room(request_policy, context, bound)
    by_time = floor(Int, (policy["maximum_request_seconds"] - policy["prompt_allowance_seconds"]) / (rate * policy["rate_safety_factor"]))
    by_context <= by_time ? (by_context, "context") : (by_time, "time")
end

"""The saved request with only max_tokens raised to cap."""
function escalate_request(request, cap)
    cap > request["max_tokens"] || error("Escalation must raise max_tokens")
    revised = deepcopy(request); revised["max_tokens"] = cap
    restored = deepcopy(revised); restored["max_tokens"] = request["max_tokens"]
    restored == request || error("A field other than max_tokens changed")
    revised
end

"""Records begun in an answer, also when it was cut off (every record opens with its place object)."""
records_reached(content) = length(collect(eachmatch(r"\"place\"\s*:\s*\{", content)))

"""One resource-request entry. `kind` is input_exceeds_context, output_exceeds_context_room or output_exceeds_time_budget."""
function resource_request(kind; model, document_id, source, served_context, input_token_bound, buckets,
                          native_prompt_tokens=nothing, max_tokens=nothing, completion_tokens=nothing,
                          records=nothing, seconds_per_output_token=nothing, request_policy=nothing)
    entry = Dict{String,Any}("kind"=>kind, "model"=>model, "document_id"=>document_id, "source"=>source,
        "served_context_tokens"=>served_context, "input_token_bound"=>input_token_bound, "magnitude_buckets"=>buckets)
    isnothing(native_prompt_tokens) || (entry["native_prompt_tokens"] = native_prompt_tokens)
    isnothing(max_tokens) || (entry["max_tokens"] = max_tokens)
    isnothing(completion_tokens) || (entry["completion_tokens_reached"] = completion_tokens)
    isnothing(records) || (entry["records_reached"] = records)
    if !isnothing(seconds_per_output_token)
        entry["seconds_per_output_token"] = seconds_per_output_token
        isnothing(request_policy) || (entry["seconds_needed_at_context_room"] =
            ceil(Int, room(request_policy, served_context, input_token_bound) * seconds_per_output_token))
    end
    entry
end

"""Requests counted by field and magnitude bucket (a document counts once in each of its buckets)."""
function magnitude_counts(requests)
    counts = Dict{Tuple{String,String,String},Int}()
    for r in requests, (field, buckets) in r["magnitude_buckets"], bucket in buckets
        key = (r["kind"], field, bucket); counts[key] = get(counts, key, 0) + 1
    end
    [Dict("kind"=>k, "field"=>f, "bucket"=>b, "requests"=>n) for ((k, f, b), n) in sort(collect(counts))]
end
end
