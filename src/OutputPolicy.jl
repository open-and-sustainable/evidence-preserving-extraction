"""
Output policy (output-policy-v1): the output cap of one request. The frozen request policy keeps
deciding admission (input bound plus output reserve plus safety margin must fit the planned context);
this layer only raises max_tokens into the room the planned context leaves, up to a maximum.
"""
module OutputPolicy
using TOML
export load_output_policy, output_cap, apply_output_policy

function load_output_policy(path, request_policy)
    policy = TOML.parsefile(path)
    policy["admission_output_reserve_tokens"] == request_policy["output_reserve_tokens"] ||
        error("Output policy admits documents with another output reserve than the frozen protocol")
    policy["maximum_output_tokens"] >= request_policy["output_reserve_tokens"] || error("Output policy lowers the cap")
    policy
end

"""max_tokens for an input bound: the policy maximum or the room the planned context leaves, whichever is smaller."""
function output_cap(policy, request_policy, bound)
    room = request_policy["planned_context_tokens"] - bound - request_policy["safety_margin_tokens"]
    room >= policy["admission_output_reserve_tokens"] || error("Input bound $bound is not admitted: it leaves $room output tokens")
    min(policy["maximum_output_tokens"], room)
end

"""The request with max_tokens set by the output policy; any other change is an error."""
function apply_output_policy(request, policy, request_policy, bound)
    request["max_tokens"] == request_policy["output_reserve_tokens"] || error("Request does not carry the frozen output reserve")
    revised = deepcopy(request)
    revised["max_tokens"] = output_cap(policy, request_policy, bound)
    restored = deepcopy(revised); restored["max_tokens"] = request["max_tokens"]
    restored == request || error("A field other than max_tokens changed")
    revised
end
end
