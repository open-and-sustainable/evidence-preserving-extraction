include(joinpath(@__DIR__,"..","src","PromptReview.jl"))
using .PromptReview
@testset "Money retention does not equate different numbers" begin
    monetary(amount,currency)=Dict("amount_as_written"=>amount,"currency_as_written"=>currency)
    @test monetary_expression_key(monetary("\$20 million","\$"))==monetary_expression_key(monetary("20 million","\$"))
    @test monetary_expression_key(monetary("£20 million","£"))=="20 million"
    @test monetary_expression_key(monetary("20 million dollars","dollars"))=="20 million"
    @test monetary_expression_key(monetary("\$1","\$"))!=monetary_expression_key(monetary("\$10","\$"))
    @test monetary_expression_key(monetary("1.5 million","\$"))!=monetary_expression_key(monetary("1,500,000","\$")) # No unregistered conversion.
    @test isnothing(monetary_expression_key(monetary(nothing,nothing)))
    @test isnothing(monetary_expression_key(monetary("\$","\$")))
end
