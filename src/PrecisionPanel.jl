const FORMATS = ("Q3_K_M", "Q4_K_M", "Q5_K_M", "Q6_K", "Q8_0")
const DEPLOYMENT_ONLY = ("gemma4:12b-it","gemma4:31b-it","qwen3.5:27b")
const CONTROLS = ("source_weights","tokenizer","template","decoding","gpu_placement")

function precision_controls(spec, groups, key)
    lowercase(spec["checkpoint"]) in DEPLOYMENT_ONLY && return "package_differences"
    controls = get(spec,"verified",Row())
    all(k->get(controls,k,false) === true, CONTROLS) || return "unverified_controls"
    for setting in spec["settings"]
        for r in values(get(groups,key(setting),Group()))
            responded(r) || continue
            get(r,"actual_window",nothing) == setting["window"] || return "unverified_window"
            nonblank(get(setting,"model_digest",nothing)) &&
                get(r,"model_digest",nothing) == setting["model_digest"] || return "unverified_model"
            get(r,"gpu_placement",nothing) == "full" || return "unverified_placement"
        end
    end
    nothing
end

# Use the same article set at every setting of a precision series. Differences
# for individual pairs are reported separately, with their own denominators.
function common_panel(groups, settings, key, outcomes, draws, seed)
    panels = [get(groups,key(s),Group()) for s in settings]
    ids = sort!(collect(intersect(map(keys,panels)...)))
    result = NamedTuple[]
    for name in outcomes
        complete = [id for id in ids if all(p -> !isnothing(outcome(p[id],name)),panels)]
        weights = [maximum(weight(p[id]) for p in panels) for id in complete]
        means = [(; condition=s["condition"],
            interval([outcome(p[id],name) for id in complete],weights,draws,seed)...)
            for (s,p) in zip(settings,panels)]
        push!(result,(; outcome=name, common=length(complete), means))
    end
    (; scheduled=length(ids), outcomes=result)
end

function precision_panels(groups, plan)
    results = NamedTuple[]
    draws, seed = get(plan,"draws",2000), get(plan,"seed",1)
    for spec in get(plan,"precision_panels",[])
        checkpoint = spec["checkpoint"]
        variant = get(spec,"variant","original")
        level = spec["level"]
        settings = spec["settings"]
        !isempty(settings) || error("Empty precision panel")
        available = Dict((s["window"],s["format"])=>s for s in settings)
        length(available) == length(settings) && allunique([s["condition"] for s in settings]) ||
            error("Duplicate precision condition")
        all(s->s["format"] in FORMATS && s["window"] in (16384,32768,49152,65536),settings) ||
            error("Unexpected precision setting")
        key(s) = (variant,s["condition"],level)
        reason = precision_controls(spec,groups,key)
        outcomes = get(spec,"outcomes",DEFAULT_OUTCOMES)
        summaries = NamedTuple[]
        function contrast(kind,window,keys; per_bit=false)
            conditions = [get(available,k,nothing) for k in keys]
            if any(isnothing,conditions)
                push!(summaries,(; kind, window, keys, status="absent", measures=nothing))
                return
            end
            scale = 1.0
            if per_bit
                bits = [get(s,"bits_per_weight",nothing) for s in conditions]
                if any(isnothing,bits)
                    push!(summaries,(; kind, window, keys, status="unknown_bits", measures=nothing))
                    return
                end
                bits[1] > bits[2] > 0 || error("Expected increasing measured precision")
                scale = inv(bits[1]-bits[2])
            end
            cells = key.(conditions)
            measures = [paired(groups,cells,name;draws,seed,scale,nested=true) for name in outcomes]
            push!(summaries,(; kind,window,keys,status="scheduled",measures))
        end
        base = [(16384,"Q4_K_M"),(16384,"Q8_0")]
        for window in sort!(unique([s["window"] for s in settings]))
            pair = [(window,"Q4_K_M"),(window,"Q8_0")]
            contrast("Q4_minus_Q8",window,pair)
            window == 16384 || contrast("window_interaction",window,vcat(pair,base))
            if any(f->haskey(available,(window,f)),("Q3_K_M","Q5_K_M","Q6_K"))
                for i in 2:length(FORMATS)
                    contrast("change_per_bit",window,[(window,FORMATS[i]),(window,FORMATS[i-1])];
                             per_bit=true)
                end
            end
        end
        push!(results,(; checkpoint, level, variant, reason,
            complete_panel=common_panel(groups, settings, key, outcomes, draws, seed),
            interpretation=isnothing(reason) ? "controlled_precision" : "deployment_only",
            comparisons=summaries))
    end
    results
end
