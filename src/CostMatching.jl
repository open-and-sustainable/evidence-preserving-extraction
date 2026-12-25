# Select comparisons from timings only. Use the full scheduled intersection,
# never a different subset of articles for a cheaper or less reliable member.
function price_matches(groups,plan)
    matches = NamedTuple[]
    specs = Row[]
    contrasts = Row[]
    panels = get(plan,"precision_panels",[])
    for level in sort!(unique([s["level"] for s in panels])), format in ("Q4_K_M","Q8_0")
        candidates = Dict{String,String}()
        for panel in panels
            panel["level"]==level && get(panel,"variant","original")=="original" || continue
            for s in panel["settings"]
                s["window"]==16384 && s["format"]==format || continue
                candidates[s["condition"]] = panel["checkpoint"]
            end
        end
        isempty(candidates) && continue
        release(m) = first(split(candidates[m],':'))
        family(m) = replace(release(m),r"[\d.]+$"=>"")
        rows(m) = get(groups,("original",m,level),Group())
        ids = sort!(collect(intersect([keys(rows(m)) for m in keys(candidates)]...)))
        elapsed = Dict{String,Float64}()
        for m in keys(candidates)
            isempty(ids) && continue
            all(id->begin
                r=rows(m)[id]
                (responded(r) || r["status"]=="abstention") && haskey(r["cost"],"seconds") &&
                    r["cost"]["seconds"]>0
            end,ids) || continue
            elapsed[m] = mean(rows(m)[id]["cost"]["seconds"] for id in ids)
        end
        price(members) = sum(m->elapsed[m],members)
        for series in sort!(unique(release.(keys(candidates))))
            target = sort!([m for m in keys(candidates) if release(m)==series])
            length(target)==3 || continue
            tag = "$series-$format-L$level"
            if !all(m->haskey(elapsed,m),target)
                push!(matches,(; tag,n=length(ids),status="incomplete",target))
                continue
            end
            base = price(target)
            eligible = sort!([m for m in keys(elapsed) if family(m)!=family(first(target))])
            triples = [[a,b,c] for a in eligible for b in eligible for c in eligible
                       if a<b<c && allunique((family(a),family(b),family(c)))]
            target_name = "$tag-sizes"
            push!(specs, Row("name"=>target_name,"members"=>target,"level"=>level,"ids"=>ids))
            for (kind,choices) in (("families",triples),("single",[[m] for m in eligible]))
                if isempty(choices)
                    push!(matches,(; tag,n=length(ids),kind,status="unavailable",target))
                    continue
                end
                members = argmin(x->abs(price(x)-base),choices)
                gap = (price(members)-base)/base
                accept = abs(gap)<=0.10
                push!(matches,(; tag,n=length(ids),kind,status=accept ? "matched" : "outside_tolerance",
                               target,members,seconds=base,alternative_seconds=price(members),gap))
                accept || continue
                name = "$tag-$kind"
                push!(specs, Row("name"=>name,"members"=>members,"level"=>level,"ids"=>ids))
                push!(contrasts,Row("name"=>"$tag sizes minus $kind","nested"=>true,
                    "cells"=>[Row("condition"=>x,"level"=>level) for x in (target_name,name)]))
            end
        end
    end
    (; matches,specs,contrasts)
end

function cost_comparisons!(rows, cases, plan)
    pricing = price_matches(group_rows(filter(r->get(r,"detailed",false),rows)),plan)
    for case in cases
        specs = [s for s in pricing.specs if case.id in s["ids"]]
        isempty(specs) && continue
        initial = length(case.rows)
        add_ensembles!(case.rows,case.answers,case.refs,case.label,Row("ensembles"=>specs))
        for r in case.rows[initial+1:end]
            r["probability"] = case.probability
            push!(rows,r)
        end
    end
    pricing
end
