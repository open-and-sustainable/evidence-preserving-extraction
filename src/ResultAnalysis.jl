module ResultAnalysis

using CSV, Dates, JSON3, Random, Statistics
include("SourceRetrieval.jl")
using .SourceRetrieval

# Keep the evidence checker pinned independently of the transport environment.
pushfirst!(LOAD_PATH, joinpath(@__DIR__, "..", "environments", "jacquard"))
try
    @eval import Jacquard
finally
    popfirst!(LOAD_PATH)
end

const Row = Dict{String,Any}
const Item = Dict{String,String}
const MENTIONS = ("amount", "place", "time", "hazard")
const FIELDS = ("damage", "amount", "place", "time", "cause", "event", "speaker", "certainty")
const STATUSES = ("claim", "empty", "abstention", "overflow", "failure", "invalid", "missing")
const COSTS = ("seconds", "load_seconds", "input_tokens", "output_tokens", "reasoning_tokens")
const REPO = dirname(@__DIR__)

include("EvidenceScoring.jl")
include("StormAgreement.jl")
include("PairedAnalysis.jl")
include("Ensembles.jl")
include("PrecisionTrends.jl")
include("PrecisionPanel.jl")
include("CostMatching.jl")

function costs(run)
    out = Row()
    for key in COSTS
        v = get(run, key, nothing)
        isnothing(v) && continue
        v isa Real && !(v isa Bool) && isfinite(v) && v >= 0 &&
            (!endswith(key, "tokens") || isinteger(v)) || error("Invalid $key")
        out[key] = v
    end
    if haskey(run, "gpu_samples")
        samples = run["gpu_samples"]
        samples isa AbstractVector && !isempty(samples) || error("Expected GPU samples")
        # The transport's telemetry rows identify devices explicitly in MiB.
        if first(samples) isa AbstractDict
            devices = sort([d["index"] for d in first(samples)["gpus"]])
            allunique(devices) || error("Duplicate GPU index")
            samples = map(samples) do snapshot
                gpus = sort(snapshot["gpus"]; by=d->d["index"])
                [d["index"] for d in gpus] == devices || error("GPU set changed during inference")
                [d["used_mib"] * 2^20 for d in gpus]
            end
            out["device_indices"] = devices
        end
        first(samples) isa AbstractVector && !isempty(first(samples)) &&
            all(s -> s isa AbstractVector && length(s) == length(first(samples)) &&
                all(v -> v isa Integer && !(v isa Bool) && v >= 0, s), samples) ||
            error("Expected synchronized per-device byte counts")
        peaks = reduce((x,y) -> max.(x,y), samples)
        out["device_peak_bytes"] = peaks
        out["peak_mib"] = maximum(sum, samples) / 2^20
    end
    out
end

function probability(x)
    x isa Real && !(x isa Bool) && 0 < x <= 1 || error("Invalid inclusion probability")
    Float64(x)
end

function reference(article, level)
    ref = get(get(article, "references", Row()), "L$level", nothing)
    isnothing(ref) && return nothing
    answer = parse_answer(ref, level)
    decided(answer) || error("Invalid reference for L$level")
    answer
end

function analyze_article(article, storms, plan, curves, cases)
    id, content = article["article_id"], article["content"]
    variant = get(article, "variant", "original")
    all(nonblank, (id, content, variant)) || error("Missing article ID, text or variant")
    p = probability(article["inclusion_probability"])
    label = get(article, "detection_reference", nothing)
    isnothing(label) || label isa Bool || error("Expected an independent Boolean reference")
    answers = Dict{Tuple{String,Int},Answer}()
    refs = Dict{Int,Union{Answer,Nothing}}()
    for level in 0:8
        ref = reference(article,level)
        refs[level] = ref
        isnothing(ref) && continue
        if !isnothing(label) && positive(ref) != label
            error("Conflicting detection references for $id")
        end
        label = positive(ref)
    end
    rows = Row[]
    cache = Dict{Tuple{String,String},Any}()
    for run in article["runs"]
        condition = run["condition"]
        level = run["level"]
        nonblank(condition) && level isa Integer && !(level isa Bool) && level in 0:8 ||
            error("Invalid condition or level")
        key = (condition, level)
        haskey(answers, key) && error("Duplicate condition $condition at L$level for $id")
        a = parse_answer(run, level)
        if get(run,"complete_article",nothing) === false && decided(a)
            a = Answer("invalid")
        end
        answers[key] = a
        metrics = score(a, refs[level], label, level)
        row = Row("article_id"=>id, "variant"=>variant, "condition"=>condition,
                  "detailed"=>get(article,"detailed",true),
                  "level"=>level, "status"=>a.status, "metrics"=>metrics,
                  "probability"=>probability(get(run, "inclusion_probability", p)),
                  "cost"=>costs(run))
        for k in ("reason", "actual_window", "gpu_placement", "model_digest", "retries", "execution",
                  "sample_interval_ms", "idle_bytes","position","runtime","thinking_observed","cached_tokens")
            haskey(run,k) && (row[k] = run[k])
        end
        if haskey(run,"complete_article")
            run["complete_article"] isa Bool || error("Expected complete_article Boolean")
            row["complete_article"] = run["complete_article"]
        end
        if decided(a)
            if haskey(run,"detection_score")
                v = run["detection_score"]
                v isa Real && !(v isa Bool) && 0 <= v <= 1 || error("Invalid detection score")
                row["detection_score"] = v
            end
            row["evidence"] = verify_fields(content, run, cache)
            if variant == "original" && !isnothing(storms) && level >= 5
                row["noaa"] = [agreement(storms, c) for c in run["claims"]]
            end
        end
        push!(rows, row)
    end
    isempty(rows) && error("Empty schedule for $id")
    for curve in curves
        observe!(curve, rows, answers, refs, label)
    end
    if get(plan,"cost_matching",false) && variant=="original" && get(article,"detailed",true)
        push!(cases,(; id,rows=copy(rows),answers,refs,label,
            probability=minimum(r["probability"] for r in rows)))
    end
    add_ensembles!(rows, answers, refs, label, plan)
    rows
end

function analyze(articles; storms=nothing, plan=Row())
    defaults = Row("adjacent_levels"=>true, "seed"=>1, "draws"=>2000)
    allowed = ("adjacent_levels","seed","draws","contrasts","ensembles","family_panels","precision_panels","cost_matching")
    all(k -> k in allowed, keys(plan)) || error("Unknown analysis plan option")
    plan = merge(defaults, plan)
    seen = Set{Tuple{String,String}}()
    rows = Row[]
    cases = NamedTuple[]
    curves = [FamilyCurve(spec, get(plan,"seed",1)) for spec in get(plan,"family_panels",[])]
    for article in articles
        key = (article["article_id"], get(article, "variant", "original"))
        key in seen && error("Duplicate article and variant $key")
        push!(seen, key)
        append!(rows, analyze_article(article, storms, plan, curves,cases))
    end
    isempty(rows) && error("Empty sample")
    pricing = get(plan,"cost_matching",false) ? cost_comparisons!(rows,cases,plan) : nothing
    if !isnothing(pricing)
        plan["contrasts"] = vcat(get(plan,"contrasts",Row[]),pricing.contrasts)
    end
    groups = group_rows(rows)
    precision_groups = group_rows(filter(r->get(r,"detailed",false),rows))
    precision = precision_panels(precision_groups,plan)
    report = Row("schema_version"=>1, "plan"=>plan,
        "article_variants"=>length(seen), "conditions"=>summaries(groups),
        "comparisons"=>comparisons(groups, plan), "noaa"=>isnothing(storms) ? nothing : storm_summary(rows),
        "precision"=>precision,
        "pooled_precision"=>pool_precision(precision_groups,precision,plan),
        "cost_matches"=>isnothing(pricing) ? nothing : pricing.matches,
        "family_panels"=>[family_summary(curve,plan) for curve in curves])
    (; report, rows)
end

function analyze_file(input, output; planfile=nothing, noaa=false, repo=REPO)
    source = destination(repo, input)
    out = destination(destination(repo,"results"), output)
    ispath(out) && error("Choose a new results directory")
    plan = isnothing(planfile) ? Row() : JSON3.read(read(destination(repo,planfile),String), Row)
    storms = noaa ? load_storms(repo) : nothing
    result = open(source) do io
        analyze((JSON3.read(line, Row) for line in eachline(io) if !isempty(strip(line)));
                storms, plan)
    end
    mkpath(dirname(out))
    mktempdir(dirname(out)) do tmp
        open(io -> JSON3.write(io, result.report), joinpath(tmp,"summary.json"), "w")
        open(joinpath(tmp,"checks.jsonl"), "w") do io
            for row in result.rows
                JSON3.write(io, row)
                println(io)
            end
        end
        mv(tmp, out)
    end
    nothing
end

end
