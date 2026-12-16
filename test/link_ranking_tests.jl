include(joinpath(@__DIR__,"..","src","LinkRanking.jl"))
using .LinkRanking
const RANKING=TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v1.toml"))
@testset "Link ranking orders but never removes candidates" begin
    @test haskey(hazard_terms(["The mud trapped 19 cars"],RANKING["hazard_terms"]),"slide")
    @test isempty(hazard_terms(["Two men were reported dead",nothing],RANKING["hazard_terms"]))
    empty_field=Dict("evidence"=>nothing)
    record(evidence)=Dict("place"=>empty_field,"date"=>empty_field,"deaths"=>empty_field,"injuries"=>Dict("evidence"=>evidence),"damage_direct"=>empty_field,"loss_indirect"=>empty_field)
    row(event,relation,date_relation,after)=Dict("event_id"=>event,"place_relation"=>relation,"date_relation"=>date_relation,"claim_days_after_reference_end"=>after)
    proposal=Dict("proposals"=>[
        Dict("episode_id"=>"old_fire","source_rows"=>[row("e1","literal_source_location_extent_unverified","claim_date_inside_reference_interval",0)]),
        Dict("episode_id"=>"grand_prix","source_rows"=>[row("e2","census_place_in_county_extent_unverified","claim_date_inside_reference_interval",0)]),
        Dict("episode_id"=>"earlier_fire","source_rows"=>[row("e3","census_place_in_county_extent_unverified","claim_date_after_reference_end",20)]),
        Dict("episode_id"=>"wind","source_rows"=>[row("e4","literal_source_location_extent_unverified","claim_date_inside_reference_interval",0)])])
    types=Dict("e1"=>"Wildfire","e2"=>"Wildfire","e3"=>"Wildfire","e4"=>"High Wind")
    ranked=rank_candidates(proposal,record("Firefighters were burned"),"",types,RANKING)
    @test ranked["top_episodes"]==["old_fire"] && ranked["status"]=="unique_top_candidate_not_confirmed"
    @test length(ranked["candidates"])==4 && ranked["candidates_removed"]==0 && ranked["confirmed_links"]==0
    @test Dict(c["episode_id"]=>c["rank"] for c in ranked["candidates"])==Dict("old_fire"=>1,"grand_prix"=>2,"earlier_fire"=>3,"wind"=>4)
    unknown=rank_candidates(proposal,record("Two men were reported dead"),"",types,RANKING)
    @test unknown["hazard_source"]=="none_found" && Set(unknown["top_episodes"])==Set(["old_fire","wind"])
    @test unknown["status"]=="tied_top_candidates_not_confirmed"
    titled=rank_candidates(proposal,record("Two men were reported dead"),"Wildfires Destroy 200 Homes",types,RANKING)
    @test titled["hazard_source"]=="article_title" && titled["top_episodes"]==["old_fire"]
    heat=rank_candidates(proposal,record("heat-related deaths"),"",types,RANKING)
    @test heat["status"]=="no_hazard_compatible_candidate_not_confirmed" && length(heat["candidates"])==4
end
@testset "Event names break ties only through the narrative's primary name (link ranking v2)" begin
    settings=TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v2.toml"))
    names=settings["event_names"]
    @test event_names(["The so-called Grand Prix fire had consumed 27,200 acres"],names)==["grand prix"]
    @test event_names(["said San Bernardino Fire Chief Larry Pitzer"],names)==String[]
    @test event_names(["By early Saturday, the Lake Piru fire had spread"],names)==["lake piru"]
    @test first(event_names(["Named the Old Fire, this fire merged with the Grand Prix Fire."],names))=="old"
    field(e)=Dict("evidence"=>e)
    record=Dict("place"=>field(nothing),"date"=>field(nothing),"deaths"=>field(nothing),"injuries"=>field(nothing),
        "damage_direct"=>field("The so-called Grand Prix fire destroyed 15 homes"),"loss_indirect"=>field(nothing))
    row(event)=Dict("event_id"=>event,"place_relation"=>"census_place_in_county_extent_unverified","date_relation"=>"claim_date_inside_reference_interval","claim_days_after_reference_end"=>0)
    proposal=Dict("proposals"=>[Dict("episode_id"=>"old","source_rows"=>[row("e1")]),Dict("episode_id"=>"grand_prix","source_rows"=>[row("e2")])])
    types=Dict("e1"=>"Wildfire","e2"=>"Wildfire")
    narratives=Dict("e1"=>(nothing,"Named the Old Fire ... merged with the east flank of the Grand Prix Fire."),"e2"=>(nothing,"Named the Grand Prix Fire ... the Old Fire."))
    @test rank_candidates(proposal,record,"",types,settings;narratives)["top_episodes"]==["grand_prix"]
    @test rank_candidates(proposal,record,"",types,settings)["status"]=="tied_top_candidates_not_confirmed"  # names need narratives
    @test length(rank_candidates(proposal,record,"",types,settings;narratives)["candidates"])==2
end
@testset "Coordinated event names (link ranking v4)" begin
    settings=TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v4.toml"))["event_names"]
    @test event_names(["At least 11 people died in the Cedar and Paradise fires"],settings)==["cedar","paradise"]
    @test event_names(["the Old, Grand Prix and Padua fires burned"],settings)==["old","grand prix","padua"]
    @test event_names(["The Grand Prix fire grew. Fire Department officials said"],settings)==["grand prix"]
    @test event_names(["the Paradise fire, then the Cedar and Otay fires"],settings)==["paradise","cedar","otay"]  # order of appearance kept
    v3=TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v3.toml"))["event_names"]
    @test event_names(["the Cedar and Paradise fires"],v3)==["paradise"]   # v3 behaviour unchanged
end
@testset "A claim dated just after a row's end links within the grace (link ranking v6)" begin
    settings=merge(TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v1.toml")),Dict("after_end_grace_days"=>2))
    empty_field=Dict("evidence"=>nothing)
    record=Dict("place"=>empty_field,"date"=>empty_field,"deaths"=>Dict("evidence"=>"The flash flood killed two people"),"injuries"=>empty_field,"damage_direct"=>empty_field,"loss_indirect"=>empty_field)
    row(event,date_relation,after)=Dict("event_id"=>event,"place_relation"=>"census_place_in_county_extent_unverified","date_relation"=>date_relation,"claim_days_after_reference_end"=>after)
    episode(id,rows...)=Dict("episode_id"=>id,"source_rows"=>collect(rows))
    types=Dict("e1"=>"Flash Flood","e2"=>"Flash Flood","e3"=>"Flash Flood")
    one_day=Dict("proposals"=>[episode("flood",row("e1","claim_date_after_reference_end",1)),episode("older",row("e2","claim_date_after_reference_end",9))])
    graced=rank_candidates(one_day,record,"",types,settings)
    @test graced["top_episodes"]==["flood"] && graced["status"]=="unique_top_candidate_within_grace_after_end_not_confirmed"
    @test rank_candidates(one_day,record,"",types,TOML.parsefile(joinpath(@__DIR__,"..","config","link-ranking-v1.toml")))["status"]=="tied_top_candidates_not_confirmed"  # without the grace: 1 and 9 days after rank alike
    with_inside=Dict("proposals"=>[episode("flood",row("e1","claim_date_after_reference_end",1)),episode("ongoing",row("e3","claim_date_inside_reference_interval",0))])
    @test rank_candidates(with_inside,record,"",types,settings)["top_episodes"]==["ongoing"]          # a date inside a row still ranks first
    three_days=Dict("proposals"=>[episode("flood",row("e1","claim_date_after_reference_end",3))])
    @test rank_candidates(three_days,record,"",types,settings)["status"]=="unique_top_candidate_after_reference_end_not_confirmed"
end
