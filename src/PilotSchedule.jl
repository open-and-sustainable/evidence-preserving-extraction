const ANCHORS = (0,5,8)
const BASE = 16384
const OUTPUT = 8192

function inventory(path)
    settings = Row[]
    for r in CSV.File(path; types=String, strict=true)
        checkpoint = ismissing(r.checkpoint) ? "" : String(r.checkpoint)
        for window in parse.(Int,split(r.windows,'|'))
            push!(settings,Row("model"=>String(r.model), "condition"=>"$(r.model)@$window",
                "rank"=>window==BASE ? parse(Int,r.family_order) : 0,
                "checkpoint"=>checkpoint,"format"=>String(r.format),"window"=>window,
                "bits_per_weight"=>ismissing(r.bits_per_weight) ? nothing : parse(Float64,r.bits_per_weight),
                "model_digest"=>String(r.model_digest)))
        end
    end
    allunique([s["condition"] for s in settings]) || error("Repeated setting")
    all(s -> occursin(r"^[a-f0-9]{64}$",s["model_digest"]),settings) || error("Invalid model digest")
    settings
end

families(settings) = sort(filter(s->s["rank"]>0,settings);by=s->s["rank"])
checkpoints(settings) = sort(unique([s["checkpoint"] for s in settings if !isempty(s["checkpoint"])]))

function pilot_plan(settings,seed)
    reps = [s["condition"] for s in families(settings)]
    panels = [Row("level"=>l,"checkpoint"=>c,"settings"=>filter(s->s["checkpoint"]==c,settings))
              for c in checkpoints(settings) for l in ANCHORS]
    Row("seed"=>seed, "draws"=>2000,
        "family_panels"=>[Row("members"=>reps,"level"=>l) for l in 0:8],
        "precision_panels"=>panels, "cost_matching"=>true,
        "contrasts"=>[Row("name"=>"screening","cells"=>[Row("condition"=>m,"level"=>0) for m in reps[1:2]])])
end

function task(a,i,s,l,position)
    factor = if l==0 && s["rank"] in (1,2)
        1
    elseif l in ANCHORS && s["rank"]>0
        16
    else
        64
    end
    (; article=i, condition=s["condition"], level=l, position,
       probability=a["inclusion_probability"]/factor)
end

function schedule(articles,settings,rng)
    jobs = NamedTuple[]
    # Shared anchor calls on the detailed subset run in the precision block.
    for s in shuffle(rng,families(settings))
        batch = NamedTuple[]
        for (i,a) in enumerate(articles), l in 0:8
            eligible = (s["rank"]<=2 && l==0) || (a["family"] && l in ANCHORS) || a["detailed"]
            eligible || continue
            a["detailed"] && l in ANCHORS && !isempty(s["checkpoint"]) && continue
            push!(batch,task(a,i,s,l,0))
        end
        append!(jobs,shuffle!(rng,batch))
    end
    detailed = findall(a->a["detailed"],articles)
    for checkpoint in shuffle(rng,checkpoints(settings)), l in shuffle(rng,collect(ANCHORS))
        series = shuffle(rng,filter(s->s["checkpoint"]==checkpoint,settings))
        n = length(series)
        # Randomize the assignment of extra articles when n does not divide 64.
        groups = [Int[] for _ in series]
        starts = shuffle(rng,1:n)
        for (j,i) in enumerate(shuffle(rng,detailed))
            push!(groups[starts[mod1(j,n)]],i)
        end
        for position in 1:n, k in shuffle(rng,1:n)
            s = series[k]
            for i in groups[mod1(k-position+1,n)]
                push!(jobs,task(articles[i],i,s,l,position))
            end
        end
    end
    allunique([(j.article,j.level,j.condition) for j in jobs]) || error("Repeated inference task")
    jobs
end
