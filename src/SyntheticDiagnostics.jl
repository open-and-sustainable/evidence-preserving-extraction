module SyntheticDiagnostics
using JSON3
export compare_fixture

const FIELDS = ("deaths","injuries","damage_direct","loss_indirect","ambiguities","place_date")

function signatures(output, field; evidence=false)
    items = String[]
    for record in output["records"]
        location = (place=record["place"]["as_written"],date=record["date"]["as_written"])
        if field == "place_date"
            item = evidence ? (;location...,place_evidence=record["place"]["evidence"],date_evidence=record["date"]["evidence"]) : location
            push!(items,JSON3.write(item))
        elseif field == "ambiguities"
            for claim in record["ambiguities"]
                item = (;location...,kind=claim["kind"])
                push!(items,JSON3.write(evidence ? (;item...,evidence=claim["evidence"]) : item))
            end
        else
            claim = record[field]
            all(isnothing(value) for value in values(claim)) && continue
            item = field in ("deaths","injuries") ?
                (;location...,value=claim["value"],upper_value=claim["upper_value"],qualification=claim["qualification"],causal_scope=claim["causal_scope"]) :
                (;location...,amount=claim["amount_as_written"],currency=claim["currency_as_written"],scope=claim["scope_as_written"],qualification=claim["qualification"])
            push!(items,JSON3.write(evidence ? (;item...,evidence=claim["evidence"]) : item))
        end
    end
    # Record splitting can repeat the same place/date legitimately. Keep
    # duplicates for impact claims so repeated tolls are still detected.
    field == "place_date" ? sort!(unique(items)) : sort!(items)
end

function multiset_difference(left, right)
    available = Dict{String,Int}()
    foreach(item->available[item]=get(available,item,0)+1,right)
    result = String[]
    for item in left
        if get(available,item,0)>0
            available[item]-=1
        else
            push!(result,item)
        end
    end
    result
end

function compare_fixture(expected, actual)
    fields = Dict{String,Any}()
    for field in FIELDS
        wanted, found = signatures(expected,field), signatures(actual,field)
        wanted_evidence, found_evidence = signatures(expected,field;evidence=true), signatures(actual,field;evidence=true)
        fields[field] = Dict("values_agree"=>wanted==found,
            "evidence_strings_agree"=>wanted_evidence==found_evidence,
            "expected_claims"=>length(wanted),"model_claims"=>length(found),
            "missing_representations"=>multiset_difference(wanted,found),
            "additional_representations"=>multiset_difference(found,wanted))
    end
    Dict("values_agree"=>all(field["values_agree"] for field in values(fields)),
         "evidence_strings_agree"=>all(field["evidence_strings_agree"] for field in values(fields)),
         "fields"=>fields,
         "interpretation"=>"Fixture representation agreement only. Evidence-string differences and alternative representations require review; these counts are not article accuracy or proof of semantic support.")
end
end
