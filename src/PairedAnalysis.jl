const GroupKey = Tuple{String,String,Int}
const Group = Dict{String,Row}
weight(r)::Float64 = inv(r["probability"])
responded(r) = r["status"] in ("claim","empty")

# Tied scores enter together. Both reference classes must be present.
function detection_curve(rows)
    eligible = [r for r in rows if haskey(r,"detection_score") && haskey(r["metrics"],"detection")]
    isempty(eligible) && return nothing
    positive_ref(r) = r["metrics"]["detection"].tp + r["metrics"]["detection"].fn == 1
    sort!(eligible; by=r->r["detection_score"], rev=true)
    pos = sum((weight(r) for r in eligible if positive_ref(r));init=0.0)
    neg = sum((weight(r) for r in eligible if !positive_ref(r));init=0.0)
    n = length(eligible)
    if pos == 0 || neg == 0
        return (; n, auc=nothing, points=nothing)
    end
    points = NamedTuple[(; threshold=nothing, fpr=0.0, recall=0.0, precision=nothing)]
    tp = fp = auc = 0.0
    for (i,r) in enumerate(eligible)
        threshold = r["detection_score"]
        if positive_ref(r)
            tp += weight(r)
        else
            fp += weight(r)
        end
        i < n && eligible[i+1]["detection_score"] == threshold && continue
        fpr, recall = fp/neg, tp/pos
        auc += (fpr - last(points).fpr) * (recall + last(points).recall)/2
        push!(points, (; threshold, fpr, recall, precision=tp/(tp+fp)))
    end
    (; n, auc, points)
end

function group_rows(rows)
    groups = Dict{GroupKey,Group}()
    for r in rows
        key = (r["variant"],r["condition"],r["level"])
        group = get!(Group,groups,key)
        id = r["article_id"]
        haskey(group,id) && error("Duplicate result for $key, $id")
        group[id] = r
    end
    groups
end

function cost_summary(rows)
    out = Row()
    # Preserve the overall measured cost and make differences in deployment visible.
    if any(r->haskey(r,"execution"),rows)
        groups = Dict{Tuple{String,Int,Bool},Vector{Row}}()
        for r in rows
            e = get(r,"execution",Row())
            key = (get(e,"mode","unrecorded"),get(e,"gpu_index",-1),get(e,"overlap",false))
            push!(get!(groups,key,Row[]),r)
        end
        out["by_execution"] = map(sort!(collect(keys(groups)))) do key
            mode,device,overlap = key
            subset = groups[key]
            timed = filter(r->haskey(r["cost"],"seconds"),subset)
            seconds = isempty(timed) ? nothing :
                sum(weight(r)*r["cost"]["seconds"] for r in timed)/sum(weight,timed)
            (; mode, gpu_index=device<0 ? nothing : device, overlap=mode=="pinned" ? overlap : nothing,
               n=length(subset), timed=length(timed), mean_seconds=seconds)
        end
    end
    for k in (COSTS..., "peak_mib", "aggregation_seconds")
        available = [r for r in rows if haskey(r["cost"], k)]
        isempty(available) && continue
        w = weight.(available)
        v = [r["cost"][k] for r in available]
        out[k] = (; n=length(v), mean=sum(w .* v)/sum(w), maximum=maximum(v))
    end
    scored = [r for r in rows if haskey(r["metrics"],"record")]
    timed = [r for r in scored if haskey(r["cost"],"seconds")]
    out["timed_scored_articles"] = length(timed)
    out["seconds_per_correct_record"] = isempty(timed) ? nothing :
        ratio(sum(weight(r)*r["cost"]["seconds"] for r in timed),
              sum(weight(r)*r["metrics"]["record"].tp for r in timed))
    out
end

function summarize_group(group)
    rows = [group[id] for id in sort!(collect(keys(group)))]
    w = weight.(rows)
    answered = filter(responded,rows)
    status = counts(r["status"] for r in rows)
    measures = Row()
    for key in unique([k for r in rows for k in keys(r["metrics"])])
        entries = [(weight(r),r["metrics"][key]) for r in rows if haskey(r["metrics"],key)]
        measures[key] = metric_summary(entries,key)
    end
    checks = [e for r in rows for e in get(r,"evidence",[])]
    quoted = filter(e -> e.status != "missing_evidence", checks)
    checks_by_status = counts(e.status for e in checks)
    coverage = [r for r in rows if haskey(r,"complete_article")]
    complete = filter(r->r["complete_article"], coverage)
    fit = isempty(coverage) ? nothing : sum(weight,complete;init=0.0)/sum(weight,coverage)
    flagged = [r for r in answered if r["status"] == "claim"]
    rate = isempty(answered) ? nothing : sum(weight,flagged; init=0.0)/sum(weight,answered)
    (; scheduled=length(rows), answered=length(answered), status,
       reasons=counts(r["reason"] for r in rows if haskey(r,"reason")),
       weighted_status=Dict(k=>sum(weight(r) for r in rows if r["status"]==k)/sum(w)
                            for k in keys(status)),
       complete_article=(; n=length(coverage), complete=length(complete), rate=fit),
       response_rate=sum(weight,answered; init=0.0)/sum(w), flag_rate=rate,
       flag_variance=isnothing(rate) ? nothing : rate*(1-rate),
       evidence=(; fields=length(checks), statuses=checks_by_status,
                 exact_quote_fraction=ratio(count(e->e.exact,quoted),length(quoted)),
                 supported_fraction=ratio(get(checks_by_status,"supported",0),length(checks))),
       scores=measures, cost=cost_summary(rows), detection_curve=detection_curve(rows),
       noaa=any(r->haskey(r,"noaa"),rows) ? storm_summary(rows) : nothing)
end

summaries(groups) = [(; variant=v, condition=c, level=l, summarize_group(groups[(v,c,l)])...)
    for (v,c,l) in sort!(collect(keys(groups)))]

# Binary outcomes are expressed as percentages so paired changes are in points.
function outcome(r, name)
    status = r["status"]
    name == "response" && return 100.0 * responded(r)
    name == "complete_article" && return haskey(r,name) ? 100.0*r[name] : nothing
    name in STATUSES && return 100.0 * (status == name)
    name == "flag" && return responded(r) ? 100.0 * (status == "claim") : nothing
    if name in (COSTS..., "peak_mib", "aggregation_seconds")
        return get(r["cost"],name,nothing)
    end
    if name == "evidence_error"
        fields = get(r,"evidence",[])
        return isempty(fields) ? nothing : 100.0 * any(e -> e.status != "supported",fields)
    end
    if name in ("accuracy","false_positive_rate","recall")
        d = get(r["metrics"],"detection",nothing)
        isnothing(d) && return nothing
        name == "accuracy" && return 100.0 * (d.tp + d.tn)
        name == "recall" && return d.tp + d.fn == 1 ? 100.0 * d.tp : nothing
        return d.fp + d.tn == 1 ? 100.0 * d.fp : nothing
    end
    prefix = "exact_"
    startswith(name,prefix) || error("Unknown outcome $name")
    field = name[length(prefix)+1:end]
    field in ("record","attribution",FIELDS...,("mention_" .* MENTIONS)...,("linked_" .* FIELDS[2:end])...) ||
        error("Unknown exact-match outcome $field")
    m = get(r["metrics"],field,nothing)
    # No credit for matching two absent optional values.
    (isnothing(m) || m.tp+m.fp+m.fn == 0) && return nothing
    100.0 * (m.fp+m.fn == 0)
end

function interval(differences, weights, draws, seed)
    n = length(differences)
    n == 0 && return (; n, estimate=nothing, ci95=nothing)
    estimate = sum(differences .* weights) / sum(weights)
    n == 1 && return (; n, estimate, ci95=nothing)
    rng = Xoshiro(seed)
    replicates = Vector{Float64}(undef, draws)
    for j in 1:draws
        total = denominator = 0.0
        for _ in 1:n
            i = rand(rng,1:n)
            total += differences[i] * weights[i]
            denominator += weights[i]
        end
        replicates[j] = total/denominator
    end
    (; n, estimate, ci95=quantile(replicates,[0.025,0.975]))
end

# Each row of a contrast is the same article across two or four cells.
# For the nested pilot, the most restrictive sample gives the joint probability.
function paired(groups, cells, outcome_name; draws=2000, seed=1, nested=false, scale=1.0)
    length(cells) in (2,4) && allunique(cells) || error("Expected two or four distinct cells")
    panels = [get(groups,key,Group()) for key in cells]
    ids = sort!(collect(intersect(map(keys,panels)...)))
    delta, w, discordant = Float64[], Float64[], Float64[]
    persistent = resolved = introduced = 0
    for id in ids
        rows = [panel[id] for panel in panels]
        y = [outcome(row, outcome_name) for row in rows]
        any(isnothing,y) && continue
        weights = weight.(rows)
        nested || allequal(weights) || error("Specify a common sample or nested inclusion probabilities")
        push!(w, maximum(weights))
        change = y[1] - y[2]
        if length(y) == 4
            change -= y[3] - y[4]
        elseif outcome_name == "flag"
            push!(discordant, 100.0*(y[1] != y[2]))
        elseif startswith(outcome_name,"exact_")
            persistent += y[1] == y[2] == 0
            resolved += y[1] == 100 && y[2] == 0
            introduced += y[1] == 0 && y[2] == 100
        end
        push!(delta, change * scale)
    end
    errors = length(cells)==2 && startswith(outcome_name,"exact_") ?
        (; persistent, resolved, introduced) : nothing
    (; outcome=outcome_name, scheduled_pairs=length(ids), errors,
       interval(delta,w,draws,seed)...,
       disagreement=isempty(discordant) ? nothing : interval(discordant,w,draws,seed))
end

const DEFAULT_OUTCOMES = ("response","complete_article","flag","abstention","overflow","failure","invalid",
    "missing","evidence_error","accuracy","false_positive_rate","recall","exact_record",
    "exact_linked_cause","exact_attribution","seconds","peak_mib")

function comparisons(groups, plan)
    draws, seed = get(plan,"draws",2000), get(plan,"seed",1)
    draws isa Integer && draws > 0 && seed isa Integer && seed >= 0 || error("Invalid bootstrap settings")
    results = NamedTuple[]
    specs = Row[]
    if get(plan,"adjacent_levels",true)
        for (v,c,l) in sort!(collect(keys(groups)))
            haskey(groups,(v,c,l-1)) || continue
            cells = [Row("variant"=>v,"condition"=>c,"level"=>level) for level in (l,l-1)]
            outcomes = collect(DEFAULT_OUTCOMES)
            if l >= 2
                append!(outcomes, "exact_mention_" .* MENTIONS)
            end
            if l >= 3
                push!(outcomes,"exact_damage")
                append!(outcomes,"exact_linked_" .* FIELDS[2:l-1])
            end
            push!(specs,Row("name"=>"$v $c L$l minus L$(l-1)", "cells"=>cells,
                            "nested"=>true,"outcomes"=>unique(outcomes)))
        end
    end
    append!(specs,get(plan,"contrasts",[]))
    for spec in specs
        cells = GroupKey[(get(c,"variant","original"),c["condition"],c["level"]) for c in spec["cells"]]
        scale = 1.0
        if haskey(spec,"bits_per_weight")
            bits = spec["bits_per_weight"]
            length(cells) == length(bits) == 2 && all(>(0),bits) && bits[1] != bits[2] ||
                error("Per-bit changes require two measured precisions")
            scale = inv(bits[1]-bits[2])
        end
        measures = [paired(groups,cells,k; draws,seed,nested=get(spec,"nested",false),scale)
                     for k in get(spec,"outcomes",DEFAULT_OUTCOMES)]
        push!(results,(; name=spec["name"], cells=spec["cells"], measures))
    end
    results
end
