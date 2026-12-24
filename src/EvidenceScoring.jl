struct Answer
    status::String
    mentions::Vector{Item}
    claims::Vector{Item}
end
Answer(status) = Answer(status, Item[], Item[])
positive(a) = a.status == "claim"
decided(a) = a.status in ("claim", "empty")
nonblank(v) = v isa AbstractString && !isempty(strip(v))
normalized(v) = join(split(v), " ")

function read_items(items, fields; mentions=false)
    items isa AbstractVector || return nothing
    result = Item[]
    for item in items
        item isa AbstractDict || return nothing
        values = Item()
        for (k,v) in item
            if k == "evidence"
                v isa AbstractDict && all(f -> f in fields && haskey(item,f) &&
                    nonblank(v[f]), keys(v)) || return nothing
            elseif k == "noaa" && !mentions
                v isa AbstractDict || return nothing
            elseif k in fields && nonblank(v)
                values[k] = normalized(v)
            else
                return nothing
            end
        end
        (mentions ? length(values) == 1 : haskey(values, "damage")) || return nothing
        push!(result, values)
    end
    result
end

# A malformed output is never converted into an explicit negative.
function parse_answer(run, level)
    invalid = Answer("invalid")
    run isa AbstractDict || return invalid
    status = get(run, "status", nothing)
    status in STATUSES || return invalid
    a = Answer(status)
    !decided(a) && return a
    mentions = read_items(get(run, "mentions", level < 1 ? [] : nothing), MENTIONS; mentions=true)
    items = read_items(get(run, "claims", level < 2 ? [] : nothing), FIELDS[1:level])
    (isnothing(mentions) || isnothing(items)) && return invalid
    level == 0 && !isempty(mentions) && return invalid
    if level < 2
        isempty(items) || return invalid
    else
        positive(a) == !isempty(items) || return invalid
    end
    Answer(status, mentions, items)
end

const CONTRACT = (id="reported-text", language_table="en",
    schema=(type="object", properties=(field=(type="object",),)),
    claims=[(path="#/field", kind="text")])

function verify_text(content, value, passage)
    req = (contract=CONTRACT, document=(document_id="article", text=content, language="en"),
           extraction=(field=(as_written=value, evidence=passage),))
    checked = JSON3.read(Jacquard.check_json(JSON3.write(req)), Row)
    checked["ok"] || error("Jacquard could not check the extraction")
    report = checked["report"]
    claim = only(report["claims"])
    q = get(claim,"quote",Row())
    (; status=claim["status"], exact=get(q,"exact",false),
       occurrences=get(q,"occurrences",Any[]), version=report["jacquard_version"])
end

function verify_fields(content, run, cache)
    checks = NamedTuple[]
    for section in ("mentions","claims"), (i,item) in enumerate(get(run,section,[]))
        for key in (section == "claims" ? FIELDS : MENTIONS)
            haskey(item,key) || continue
            passage = get(get(item,"evidence",Row()), key, nothing)
            result = if isnothing(passage)
                (; status="missing_evidence", exact=false, occurrences=Any[], version=nothing)
            else
                get!(cache, (item[key], passage)) do
                    verify_text(content, item[key], passage)
                end
            end
            push!(checks, (; section, index=i, field=key, result...))
        end
    end
    checks
end

# Canonical tuples retain all associations, including multiple attributions for
# one item. Repeated predictions cannot consume the same reference twice.
canonical(item) = Tuple(sort!(collect(item); by=first))
function counts(xs)
    c = Dict{Any,Int}()
    for x in xs
        c[x] = get(c,x,0) + 1
    end
    c
end
function overlap(pred, gold)
    p, g = counts(pred), counts(gold)
    matched = sum((min(n,get(g,k,0)) for (k,n) in p); init=0)
    (; tp=matched, fp=length(pred)-matched, fn=length(gold)-matched)
end

function score(a, ref, label, level)
    measures = Row()
    decided(a) || return measures
    if !isnothing(label)
        measures["detection"] = (; tp=Int(label && positive(a)), fp=Int(!label && positive(a)),
                                 fn=Int(label && !positive(a)), tn=Int(!label && !positive(a)))
    end
    (isnothing(ref) || level == 0) && return measures
    for f in MENTIONS
        values(items) = [c[f] for c in items if haskey(c,f)]
        measures["mention_$f"] = overlap(values(a.mentions), values(ref.mentions))
    end
    level == 1 && return measures
    measures["record"] = overlap(canonical.(a.claims), canonical.(ref.claims))
    for f in FIELDS[1:level]
        # Test the value alone and then the same value with its damage anchor.
        linked(items) = [(c["damage"], c[f]) for c in items if haskey(c,f)]
        p, g = linked(a.claims), linked(ref.claims)
        bare = overlap(last.(p), last.(g))
        measures[f] = bare
        f == "damage" && continue
        relation = overlap(p, g)
        measures["linked_$f"] = (; relation..., wrong_link=bare.tp - relation.tp)
    end
    if level >= 5
        # Two sources can disagree about the same cause for the same damage.
        # Keep the speaker and modality attached to the reported attribution.
        attribution(items) = [Tuple(get(c,k,nothing) for k in ("damage","cause","speaker","certainty"))
                              for c in items if haskey(c,"cause")]
        measures["attribution"] = overlap(attribution(a.claims),attribution(ref.claims))
    end
    measures
end

ratio(a,b) = iszero(b) ? nothing : a/b

function metric_summary(entries, name)
    total(key) = sum(w * getproperty(m, key) for (w,m) in entries)
    tp, fp, fn = total(:tp), total(:fp), total(:fn)
    out = Row("n"=>length(entries), "tp"=>tp, "fp"=>fp, "fn"=>fn,
              "precision"=>ratio(tp,tp+fp), "recall"=>ratio(tp,tp+fn),
              "f1"=>ratio(2tp,2tp+fp+fn))
    if name == "detection"
        tn = total(:tn)
        merge!(out, Row("tn"=>tn,"false_positive_rate"=>ratio(fp,fp+tn),
              "accuracy"=>ratio(tp+tn,tp+tn+fp+fn),
              "reference_negatives"=>count(e -> e[2].tn + e[2].fp > 0, entries)))
    elseif startswith(name,"linked_")
        out["wrong_link"] = total(:wrong_link)
    end
    out
end
