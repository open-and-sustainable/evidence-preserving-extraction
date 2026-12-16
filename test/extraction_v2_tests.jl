# extraction-v2 (event name and hazard type) and link-ranking-v5, which uses them.
include(joinpath(@__DIR__,"..","src","ExtractionContractV2.jl"))
using .ExtractionContractV2
@testset "Extraction protocol v2: event and hazard fields" begin
    v2=load_contract(joinpath(@__DIR__,"..","config","extraction-v2.toml"))
    @test v2.config["status"]=="prepared_not_run"
    for example in v2.examples
        expected=JSON3.read(JSON3.write(example["expected"]),Dict{String,Any})
        @test validate_output_v2(v2,expected,example["text"])==String[]          # every example is admissible
    end
    prompt=render_prompt(v2)
    @test occursin("- event: the name of the specific event",prompt) && occursin("The Elmford fire killed two people",prompt)
    text="The Elmford fire killed two people in Elmford on Sunday."
    named=JSON3.read(JSON3.write(only(filter(c->c["id"]=="named_event",v2.examples))["expected"]),Dict{String,Any})
    bad=deepcopy(named); bad["records"][1]["event"]["as_written"]="Elmford wildfire"           # not in the quote
    @test any(occursin("event",e) for e in validate_output_v2(v2,bad,text))
    bad=deepcopy(named); bad["records"][1]["hazard"]["as_written"]=nothing                     # type without the word
    @test any(occursin("hazard",e) for e in validate_output_v2(v2,bad,text))
    bad=deepcopy(named); bad["records"][1]["hazard"]=Dict{String,Any}("type"=>nothing,"as_written"=>"fire","evidence"=>text)
    @test any(occursin("unstated hazard",e) for e in validate_output_v2(v2,bad,text))
    bad=deepcopy(named); bad["records"][1]["hazard"]["type"]="volcano"                         # closed list
    @test any(startswith(e,"schema") for e in validate_output_v2(v2,bad,text))
    v1=load_contract()
    @test !occursin("- event:",render_prompt(v1))                                              # baseline unchanged
end
@testset "Ranking from the record's own event and hazard (link ranking v5)" begin
    settings=TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v5.toml"))
    schema=JSON3.read(read(joinpath(@__DIR__,"..","schemas","extraction-v2.schema.json"),String),Dict{String,Any})
    @test Set(filter(!isnothing,schema["definitions"]["hazardClaim"]["properties"]["type"]["enum"]))==Set(keys(settings["hazard_types"]))
    field(e)=Dict("evidence"=>e)
    record(event,hazard)=Dict("place"=>field(nothing),"date"=>field(nothing),"deaths"=>field("Two people died"),"injuries"=>field(nothing),
        "damage_direct"=>field(nothing),"loss_indirect"=>field(nothing),"event"=>Dict("as_written"=>event,"evidence"=>nothing),
        "hazard"=>Dict("type"=>hazard,"as_written"=>nothing,"evidence"=>nothing))
    row(event)=Dict("event_id"=>event,"place_relation"=>"census_place_in_county_extent_unverified","date_relation"=>"claim_date_inside_reference_interval","claim_days_after_reference_end"=>0)
    proposal=Dict("proposals"=>[Dict("episode_id"=>"cedar","source_rows"=>[row("e1")]),Dict("episode_id"=>"paradise","source_rows"=>[row("e2")]),
        Dict("episode_id"=>"heat","source_rows"=>[row("e3")])])
    types=Dict("e1"=>"Wildfire","e2"=>"Wildfire","e3"=>"Excessive Heat")
    narratives=Dict("e1"=>("The Cedar Fire burned.",nothing),"e2"=>("The Paradise Fire burned.",nothing),"e3"=>(nothing,"Heat wave."))
    rank(r)=rank_candidates(proposal,r,"",types,settings;narratives)
    @test rank(record("Paradise fire","wildfire"))["top_episodes"]==["paradise"]               # event field, no English pattern on evidence
    @test rank(record("Cedar and Paradise fires","wildfire"))["top_episodes"]==["cedar","paradise"]  # several named events: tie, not one row
    @test rank(record(nothing,"heat"))["top_episodes"]==["heat"]                                 # closed hazard type
    @test rank(record(nothing,"heat"))["hazard_source"]=="record_hazard_type"
    @test rank(record(nothing,"other_weather"))["status"]=="tied_top_candidates_not_confirmed"    # unknown, never incompatible
    old=record(nothing,nothing); delete!(old,"event"); delete!(old,"hazard")
    old["deaths"]=field("The Paradise fire killed two people")
    @test rank(old)["top_episodes"]==["paradise"] && rank(old)["hazard_source"]=="claim_evidence"   # extraction-v1 records fall back
end
