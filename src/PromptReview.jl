module PromptReview
export monetary_expression_key
"""Literal amount comparison, allowing only a separately represented currency span."""
function monetary_expression_key(claim)
    amount=claim["amount_as_written"]
    isnothing(amount) && return nothing
    value=strip(amount); currency=claim["currency_as_written"]
    if !isnothing(currency) && !isempty(currency)
        startswith(value,currency) && (value=strip(chop(value;head=length(currency),tail=0)))
        endswith(value,currency) && (value=strip(chop(value;head=0,tail=length(currency))))
    end
    isempty(value) ? nothing : replace(value,r"\s+"=>" ")
end
end
