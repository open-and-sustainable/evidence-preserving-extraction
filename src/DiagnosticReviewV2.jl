module DiagnosticReviewV2
using ..ExtractionContract
export review_checks, extra_count_support, nonmonetary_amount
function extra_count_support(evidence,field,value,settings)
    isnothing(value) && return nothing
    if value==0
        noun=field=="deaths" ? "(?:deaths|fatalities)" : "injuries"
        modifiers=join(settings["extra_zero_modifiers"],"|")
        occursin(Regex("\\bno\\s+(?:reported\\s+)?(?:(?:$modifiers)\\s+)?$noun\\b","i"),evidence) && return "explicit_scoped_zero"
    end
    if field=="deaths" && value==2 && occursin(r"\bboth\s+(?:the\s+)?(?:children|people|men|women|parents|victims|workers)\s+(?:(?:were|have|had|been)\s+){0,2}(?:died|drowned|killed|perished)\b"i,evidence)
        return "both_people_with_death_predicate"
    end
    if field=="deaths" && value==1 && occursin(r"\b(?:death|fatality)\s+of\s+(?:a|an|one)\s+(?:(?:\d+-year-old|elderly|young)\s+)?(?:man|woman|person|child|boy|girl|worker|hiker|resident|motorist)\b"i,evidence)
        return "singular_person_death"
    end
    nothing
end
function nonmonetary_amount(amount,evidence,settings)
    isnothing(amount) && return false
    # Monetary rates can contain a physical unit; currency in the amount itself
    # prevents this unit heuristic from treating a stated price as an asset count.
    occursin(r"[$€£¥]|\b(?:dollars?|euros?|pounds?|yen|USD|EUR|GBP)\b"i,amount) && return false
    units=join(settings["nonmonetary_units"],"|")
    occursin(Regex("\\b(?:$units)\\b","i"),amount) && return true
    unit_seen=false
    for location in findall(amount,evidence)
        after=nextind(evidence,last(location))
        suffix=after>lastindex(evidence) ? "" : evidence[after:end]
        prefix=first(location)==firstindex(evidence) ? "" : evidence[firstindex(evidence):prevind(evidence,first(location))]
        # A repeated numeral can denote both money and an asset count in one
        # quote. Leave that ambiguity to semantic review instead of flagging it
        # as an unambiguous unit error.
        occursin(r"[$€£¥]\s*$",prefix) && return false
        unit_seen |= occursin(Regex("^\\s+(?:$units)\\b","i"),suffix)
    end
    unit_seen
end
function review_checks(contract,output,text,settings)
    baseline=validate_output(contract,output,text)
    remaining=copy(baseline); recognised=Dict{String,Any}[]; flags=Dict{String,Any}[]
    any(issue->startswith(issue,"schema:"),baseline) && return Dict("baseline_issues"=>baseline,"remaining_baseline_issues"=>remaining,"additional_literal_support"=>recognised,"semantic_review_flags"=>flags)
    for issue in baseline
        path=match(r"^#/records/([0-9]+)/(deaths|injuries)/(value|upper_value): numeric value",issue)
        isnothing(path) && continue
        index=parse(Int,path[1])+1; field=path[2]; claim=output["records"][index][field]
        evidence=claim["evidence"]
        (isnothing(evidence) || !occursin(evidence,text)) && continue
        rule=extra_count_support(evidence,field,claim[path[3]],settings)
        isnothing(rule) && continue
        filter!(!=(issue),remaining)
        push!(recognised,Dict("record_index"=>index,"field"=>field,"original_issue"=>issue,"rule"=>rule,
            "interpretation"=>"Extra literal support only; semantic attribution and reference eligibility are unverified."))
    end
    for (index,record) in enumerate(output["records"])
        for field in ("damage_direct","loss_indirect")
            claim=record[field]; evidence=claim["evidence"]
            if !isnothing(evidence) && nonmonetary_amount(claim["amount_as_written"],evidence,settings)
                push!(flags,Dict("record_index"=>index,"field"=>field,"kind"=>"nonmonetary_measure_in_monetary_field","evidence"=>evidence))
            end
        end
        injury=record["injuries"]; evidence=injury["evidence"]
        if !isnothing(evidence)
            if occursin(r"\bno reports?\b.*\bpossible injuries\b|\bpossible injuries\b.*\b(?:unknown|not reported)\b"i,evidence)
                push!(flags,Dict("record_index"=>index,"field"=>"injuries","kind"=>"injury_assertion_not_established","evidence"=>evidence))
            elseif occursin(r"\b(?:illnesses?|ambulances?|calls)\b"i,evidence) && !occursin(r"\b(?:injur\w*|hurt|wound\w*|burns?|burned|burnt)\b"i,evidence)
                push!(flags,Dict("record_index"=>index,"field"=>"injuries","kind"=>"illness_or_service_demand_without_injury_assertion","evidence"=>evidence))
            end
        end
    end
    Dict("baseline_issues"=>baseline,"remaining_baseline_issues"=>remaining,"additional_literal_support"=>recognised,"semantic_review_flags"=>flags,
        "claim_filter_applied"=>false,"human_adjudication"=>"not_performed")
end
end
