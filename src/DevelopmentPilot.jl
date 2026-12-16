module DevelopmentPilot
using SHA
export select_documents, magnitude_funnel, count_comparison
const FIELDS = ("deaths_total", "injuries_total", "damage_property_usd_cents", "damage_crops_usd_cents")
rank(salt, parts...) = bytes2hex(sha256(join((salt, parts...), '\0')))

"""Pre-output sampling. Selection uses reference strata, never extracted numbers."""
function select_documents(rows, slots, total, salt)
    chosen = Dict{String,Any}[]
    used_ids, used_episodes = Set{String}(), Set{String}()
    used_buckets = Dict(field=>Set{String}() for field in FIELDS)
    function choose(pool, reason, field=nothing)
        isempty(pool) && return false
        fresh = filter(row->isempty(intersect(Set(row["episode_ids"]),used_episodes)),pool)
        isempty(fresh) || (pool=fresh)
        if !isnothing(field)
            unseen=filter(row->any(startswith(b,"positive_") && !(b in used_buckets[field]) for b in row["buckets"][field]),pool)
            isempty(unseen) || (pool=unseen)
        end
        row=first(sort(pool;by=row->rank(salt,reason,row["document_id"])))
        picked=deepcopy(row); picked["selection_reason"]=reason
        push!(chosen,picked); push!(used_ids,row["document_id"]); union!(used_episodes,row["episode_ids"])
        for f in FIELDS; union!(used_buckets[f],row["buckets"][f]); end
        true
    end
    for field in slots
        pool=filter(row->!(row["document_id"] in used_ids) && any(startswith(b,"positive_") for b in row["buckets"][field]),rows)
        choose(pool,"positive_slot:"*field,field)
    end
    while length(chosen)<total
        choose(filter(row->!(row["document_id"] in used_ids),rows),"hash_fill") || break
    end
    length(chosen)==total || error("Not enough eligible documents for the declared cohort")
    chosen
end

function magnitude_funnel(rows, selected_ids)
    result=Dict{String,Any}[]
    for genre in sort(unique(row["genre"] for row in rows)), field in FIELDS
        buckets=sort(unique(["missing","unparsed","zero",["positive_decile_"*lpad(i,2,'0') for i in 1:10]...]))
        for bucket in buckets
            pool=filter(row->row["genre"]==genre && bucket in row["buckets"][field],rows)
            push!(result,Dict("genre"=>genre,"field"=>field,"bucket"=>bucket,
                "prepared_documents"=>length(pool),"length_eligible_documents"=>count(row->row["length_eligible"],pool),
                "length_excluded_documents"=>count(row->!row["length_eligible"],pool),
                "selected_documents"=>count(row->row["document_id"] in selected_ids,pool)))
        end
    end
    result
end

"""Only call after independent place/date/admin/evidence/claim-scope confirmation."""
function count_comparison(claim, reference; eligible=false)
    eligible || return "unresolved_link"
    isnothing(claim["evidence"]) && return "article_silent_or_potential_omission"
    qualification=claim["qualification"]
    qualification=="unquantified" && return "unquantified_claim"
    isnothing(reference) && return "reference_missing"
    qualification=="approximate" && return "approximate_requires_calibration"
    value=claim["value"]
    qualification=="exact" && return value==reference ? "exact_agreement" : "numeric_disagreement"
    compatible = qualification=="at_least" ? reference>=value :
                 qualification=="more_than" ? reference>value :
                 qualification=="at_most" ? reference<=value :
                 qualification=="less_than" ? reference<value :
                 qualification=="range" ? value<=reference<=claim["upper_value"] : false
    compatible ? "bound_or_range_compatible" : "bound_or_range_incompatible"
end
end
