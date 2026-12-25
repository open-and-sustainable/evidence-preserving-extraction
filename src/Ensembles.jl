# Each scheduled member gets at most one vote per normalized item.
function vote(answers, level)
    threshold = length(answers) ÷ 2 + 1
    entries = filter(decided, answers)
    length(entries) < threshold && return Answer("abstention")
    n = count(positive, entries)
    status = n >= threshold ? "claim" :
             length(entries) - n >= threshold ? "empty" : "abstention"
    status == "abstention" && return Answer(status)
    function majority(field)
        votes = counts(item for a in entries for item in unique(canonical.(getfield(a,field))))
        [Item(item) for item in keys(votes) if votes[item] >= threshold]
    end
    claims = majority(:claims)
    level >= 2 && status == "claim" && isempty(claims) && return Answer("abstention")
    Answer(status, majority(:mentions), claims)
end

# A voted field has textual support only if a member actually supplied a
# supported passage for that field of this exact item. Never splice claims.
function ensemble_evidence(result, members, answers, level)
    checks = NamedTuple[]
    for (section,items) in (("claims",result.claims),("mentions",result.mentions))
        for (i,item) in enumerate(items), field in sort!(collect(keys(item)))
            candidates = NamedTuple[]
            for r in members
                a = answers[(r["condition"],level)]
                source = section == "claims" ? a.claims : a.mentions
                for e in get(r,"evidence",[])
                    e.section == section && e.field == field && source[e.index] == item || continue
                    push!(candidates, e)
                end
            end
            best = argmax(e->(e.status=="supported",e.exact,e.status!="missing_evidence"), candidates)
            push!(checks,merge(best,(;index=i)))
        end
    end
    checks
end

function rotations(members; seed=1, orders=10)
    allunique(members) && !isempty(members) && orders > 0 || error("Invalid family panel")
    rng = Xoshiro(seed)
    [circshift(order,i) for _ in 1:orders for order in (shuffle(rng,members),)
     for i in 0:length(members)-1]
end

function add_ensembles!(rows, answers, refs, label, plan)
    for spec in get(plan,"ensembles",[])
        name, members, level = spec["name"], spec["members"], spec["level"]
        allunique(members) && !isempty(members) && all(nonblank,members) && nonblank(name) ||
            error("Invalid ensemble")
        keys = [(member,level) for member in members]
        # Outside the common nested subset there is no scheduled ensemble.
        all(k->haskey(answers,k),keys) || continue
        panel = [r for r in rows if r["level"] == level && r["condition"] in members]
        p = minimum(r["probability"] for r in panel)
        a = [answers[k] for k in keys]
        if length(a)==1
            combined,seconds = only(a),0.0
        else
            seconds = @elapsed combined = vote(a,level)
        end
        c = Row("aggregation_seconds"=>seconds)
        if all(r->haskey(r["cost"],"seconds"),panel)
            c["seconds"] = seconds + sum(r["cost"]["seconds"] for r in panel)
        end
        ref = refs[level]
        truth = isnothing(ref) ? label : positive(ref)
        metrics = score(combined, ref, truth, level)
        row = Row("article_id"=>first(rows)["article_id"],"variant"=>first(rows)["variant"],
                       "condition"=>name,"level"=>level,"probability"=>p,"cost"=>c,
                       "status"=>combined.status,"metrics"=>metrics,"members"=>members)
        if decided(combined)
            row["evidence"] = ensemble_evidence(combined,panel,answers,level)
        end
        push!(rows,row)
    end
end

# One accumulator per level and variant. Retain article means for inference
# and order means for the spread across compositions. Never pool votes as
# independent observations.
struct FamilyCurve
    spec::Row
    orders::Vector{Vector{String}}
    articles::Vector{String}
    weights::Vector{Float64}
    outcomes::Vector{String}
    article_means::Vector{Matrix{Float64}}
    totals::Array{Float64,3}
    denominators::Array{Float64,3}
end

function FamilyCurve(spec, seed)
    members = String.(spec["members"])
    orders = rotations(members;seed)
    outcomes = ["abstention","flag","accuracy","false_positive_rate","evidence_error","exact_record",
                "exact_linked_cause","seconds","aggregation_seconds"]
    dims = (length(outcomes),length(members),length(orders))
    FamilyCurve(spec,orders,String[],Float64[],outcomes,Matrix{Float64}[],zeros(dims),zeros(dims))
end

function observe!(curve, rows, answers, refs, label)
    spec = curve.spec
    first(rows)["variant"] == get(spec,"variant","original") || return
    level, members = spec["level"], spec["members"]
    all(m->haskey(answers,(m,level)),members) || return
    panel = Dict(r["condition"]=>r for r in rows if r["level"] == level && r["condition"] in members)
    w = maximum(weight,values(panel))
    ref = refs[level]
    truth = isnothing(ref) ? label : positive(ref)
    n = length(members)
    y = fill(NaN,length(curve.outcomes),2n,length(curve.orders))
    for (j,order) in enumerate(curve.orders)
        a = Answer[]
        panel_rows = Row[]
        runtime = 0.0
        for (k,m) in enumerate(order)
            push!(a,answers[(m,level)])
            push!(panel_rows,panel[m])
            runtime += get(panel[m]["cost"],"seconds",NaN)
            agg = @elapsed result = vote(a,level)
            scores = score(result, ref, truth, level)
            row = Row("status"=>result.status,"metrics"=>scores,
                      "cost"=>Row("seconds"=>runtime+agg,"aggregation_seconds"=>agg))
            if decided(result) && level > 0
                row["evidence"] = ensemble_evidence(result,panel_rows,answers,level)
            end
            for (i,name) in enumerate(curve.outcomes)
                v = outcome(row,name)
                (isnothing(v) || !isfinite(v)) && continue
                y[i,k,j] = v
                curve.totals[i,k,j] += w*v
                curve.denominators[i,k,j] += w
                k > 1 && (y[i,n+k,j] = v-y[i,k-1,j])
            end
        end
    end
    averages = fill(NaN,length(curve.outcomes),2n)
    for index in CartesianIndices(averages)
        v = filter(isfinite,view(y,index,:))
        isempty(v) || (averages[index] = mean(v))
    end
    push!(curve.articles,first(rows)["article_id"])
    push!(curve.weights,w)
    push!(curve.article_means,averages)
end

function family_summary(curve,plan)
    output = NamedTuple[]
    n = length(curve.spec["members"])
    order = sortperm(curve.articles)
    function estimate(i,k)
        valid = filter(j -> isfinite(curve.article_means[j][i,k]), order)
        v = [curve.article_means[j][i,k] for j in valid]
        interval(v, curve.weights[valid], get(plan,"draws",2000), get(plan,"seed",1))
    end
    for k in 1:n, (i,name) in enumerate(curve.outcomes)
        means = filter(isfinite, curve.totals[i,k,:] ./ curve.denominators[i,k,:])
        push!(output,(; size=k, outcome=name, estimate(i,k)...,
                       change=k==1 ? nothing : estimate(i,n+k),
                       composition_range=isempty(means) ? nothing : extrema(means)))
    end
    (; articles=length(order), orders=length(curve.orders), sizes=output)
end
