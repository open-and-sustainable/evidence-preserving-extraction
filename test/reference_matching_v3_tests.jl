include(joinpath(@__DIR__,"..","src","ReferenceMatchingV3.jl"))
using .ReferenceMatchingV3
@testset "Census place resolution and post-event dates (link proposals v3)" begin
    gazetteer=mktemp() do path, io
        println(io,"STATE|STATEFP|COUNTYFP|COUNTYNAME|PLACEFP|PLACENS|PLACENAME|TYPE|CLASSFP|FUNCSTAT")
        println(io,"CA|06|115|Yuba County|1|1|Olivehurst CDP|CENSUS DESIGNATED PLACE|U1|S")
        println(io,"CA|06|067|Sacramento County|2|2|Sacramento city|INCORPORATED PLACE|C1|A")
        println(io,"CA|06|071|San Bernardino County|3|3|San Bernardino city|INCORPORATED PLACE|C1|A")
        println(io,"CA|06|071|San Bernardino County|4|4|Rancho Cucamonga city|INCORPORATED PLACE|C1|A")
        println(io,"CA|06|111|Ventura County|5|5|Simi Valley city|INCORPORATED PLACE|C1|A")
        println(io,"CA|06|111|Ventura County|6|6|Valley CDP|CENSUS DESIGNATED PLACE|U1|S")
        println(io,"NV|32|031|Washoe County|7|7|Olivehurst CDP|CENSUS DESIGNATED PLACE|U1|S")
        close(io); load_gazetteer(path)
    end
    @test gazetteer["olivehurst"]==Set(["yuba"])  # other states excluded
    @test [p["place_name"] for p in gazetteer_places("the Simi Valley area",gazetteer)]==["simi valley"]  # nested name dropped
    relative=only(gazetteer_places("Feather River north of Sacramento",gazetteer))
    @test relative["relative"] && relative["counties"]==["sacramento"]
    @test isempty(gazetteer_places("Northern California",gazetteer)) && isempty(gazetteer_places(nothing,gazetteer))

    frame(id,county,b,e;loc=nothing,type="C")=Dict{String,Any}("episode_id"=>id,"event_id"=>id*"r","partition"=>"development","begin_date"=>b,"end_date"=>e,
        "administrative_type"=>type,"administrative_name"=>county,"timezone_as_reported"=>"PST","begin_location"=>loc,"end_location"=>loc)
    frames=[frame("grand_prix","SAN BERNARDINO","2003-10-21","2003-10-31";loc="FONTANA"),frame("yuba","YUBA","1997-01-02","1997-01-03";loc="ARBOGA"),
        frame("zone","SOUTHERN SACRAMENTO VALLEY","1997-01-01","1997-01-27";type="Z"),frame("eval","YUBA","1997-01-02","1997-01-03")]
    frames[4]["partition"]="evaluation"
    record(place,date)=Dict("place"=>Dict("as_written"=>place),"date"=>Dict("as_written"=>date))
    grand_prix=propose_episodes_v3(record("north of Rancho Cucamonga","late Saturday"),frames,gazetteer,"2003-10-26T07:00:00")
    row=only(only(grand_prix["proposals"])["source_rows"])
    @test row["episode_id"]=="grand_prix" && row["place_relation"]=="relative_to_census_place_county_unverified"
    @test grand_prix["confirmed_links"]==0 && !grand_prix["damage_values_used"]
    yuba=propose_episodes_v3(record("Olivehurst","1997-01-03"),frames,gazetteer)
    @test [p["episode_id"] for p in yuba["proposals"]]==["yuba"]  # county zones need a crosswalk; evaluation rows never proposed
    late=propose_episodes_v3(record("Olivehurst","1997-02-02"),frames,gazetteer)
    @test only(only(late["proposals"])["source_rows"])["claim_days_after_reference_end"]==30
    @test isempty(propose_episodes_v3(record("Olivehurst","1997-02-03"),frames,gazetteer)["proposals"])
    @test isempty(propose_episodes_v3(record("Olivehurst","1997-01-01"),frames,gazetteer)["proposals"])  # before the event begins
    @test !isempty(propose_episodes_v3(record("Olivehurst","1997-01-02"),frames,gazetteer;post_end_days=0)["proposals"])
    @test propose_episodes_v3(record("Olivehurst",nothing),frames,gazetteer)["status"]=="unresolved_place_or_date"
end
@testset "Zone crosswalk only where the zone definition still agrees (link proposals v4)" begin
    zones=mktemp() do path, io
        println(io,"CA|089|STO|E Central San Joaquin Valley|CA089|Fresno|06019|P|cc|36.7|-119.7")
        println(io,"CA|089|STO|E Central San Joaquin Valley|CA089|Madera|06039|P|cc|36.9|-119.9")
        println(io,"CA|090|STO|Kern County Mountains|CA090|Kern|06029|P|cc|35.3|-118.6")
        close(io); load_zone_crosswalk(path)
    end
    frame(code,name)=Dict{String,Any}("episode_id"=>"z"*code,"event_id"=>"r"*code,"partition"=>"development","begin_date"=>"2006-07-20","end_date"=>"2006-07-26",
        "administrative_type"=>"Z","administrative_code"=>code,"administrative_name"=>name,"begin_location"=>nothing,"end_location"=>nothing)
    frames=[frame("89","E CENTRAL S.J. VALLEY"),frame("90","SE SAN DIEGO DESERTS"),frame("91","SOMEWHERE")]
    coverage=attach_zone_counties!(frames,zones)
    @test coverage==Dict("zone_code_and_name_agree"=>1,"zone_name_disagrees_definition_changed"=>1,"zone_code_absent_from_current_file"=>1)
    gazetteer=Dict("fresno"=>Set(["fresno"]),"orange"=>Set(["orange"]),"los angeles"=>Set(["los angeles"]))
    record(place)=Dict("place"=>Dict("as_written"=>place),"date"=>Dict("as_written"=>"2006-07-24"))
    heat=propose_episodes_v3(record("Fresno-area"),frames,gazetteer)
    @test [p["episode_id"] for p in heat["proposals"]]==["z89"]
    @test only(only(heat["proposals"])["source_rows"])["place_relation"]=="census_place_in_zone_county_extent_unverified"
    counties=gazetteer_places("Los Angeles and Orange counties",gazetteer;county_mentions=true)
    @test sort([p["place_name"] for p in counties])==["los angeles","orange counties"]
    @test isempty(gazetteer_places("Orange counties",Dict("fresno"=>Set(["fresno"]))))  # no county list beyond the gazetteer
end
@testset "Zone rows take counties named in NOAA narratives (link proposals v5)" begin
    gazetteer=Dict("fresno"=>Set(["fresno"]),"madera"=>Set(["madera"]),"merced"=>Set(["merced"]),"south lake tahoe"=>Set(["el dorado"]),"kerman"=>Set(["fresno"]))
    for county in ("kings","kern","lake","el dorado"); gazetteer["x"*county]=Set([county]); end  # county list comes from gazetteer values
    frame(id)=Dict{String,Any}("episode_id"=>id,"event_id"=>id,"partition"=>"development","begin_date"=>"2006-07-16","end_date"=>"2006-07-27",
        "administrative_type"=>"Z","administrative_code"=>"90","administrative_name"=>"E CENTRAL S.J. VALLEY","begin_location"=>nothing,"end_location"=>nothing)
    frames=[frame("fresno_zone"),frame("kings_zone"),frame("tahoe_zone"),frame("silent_zone")]
    narratives=Dict("fresno_zone"=>("Fresno/Madera/Merced","Fresno City had 12 days above 105 F"),"kings_zone"=>("Kings/Kern","Fresno City had 12 days above 105 F"),
        "tahoe_zone"=>(nothing,"Snow near Lake Tahoe"),"silent_zone"=>(nothing,nothing))
    coverage=attach_narrative_places!(frames,narratives,gazetteer;bare_county_exclusions=["lake"])
    @test frames[1]["narrative_counties"]==Set(["fresno","madera","merced"]) && frames[1]["narrative_place_source"]=="event_narrative"
    @test frames[2]["narrative_counties"]==Set(["kings","kern"])  # event narrative wins over the shared episode narrative
    @test !haskey(frames[3],"narrative_counties") && !haskey(frames[4],"narrative_counties")  # bare "lake" excluded
    @test coverage==Dict("event_narrative"=>2,"no_place_named_in_narratives"=>2)
    record=Dict("place"=>Dict("as_written"=>"Fresno-area"),"date"=>Dict("as_written"=>"2006-07-24"))
    heat=propose_episodes_v3(record,frames,gazetteer)
    @test [p["episode_id"] for p in heat["proposals"]]==["fresno_zone"]
    @test only(only(heat["proposals"])["source_rows"])["place_relation"]=="census_place_in_zone_event_narrative_county_extent_unverified"
end
@testset "Claim date intervals (link proposals v6, date rules v3)" begin
    pub="2006-07-26T05:00:00"  # a Wednesday
    interval(raw)=resolve_date_v3(raw,pub)["interval"]
    @test interval(nothing)==(Date(2006,7,19),Date(2006,7,26))            # unstated: publication window
    @test interval("midafternoon")==(Date(2006,7,19),Date(2006,7,26))     # time of day only
    @test interval("Tuesday")==(Date(2006,7,25),Date(2006,7,25))          # v2 weekday kept
    @test interval("June 26")==(Date(2006,6,26),Date(2006,6,26))          # publication year
    @test interval("Oct. 28")==(Date(2005,10,28),Date(2005,10,28))        # would be after publication: previous year
    @test interval("February")==(Date(2006,2,1),Date(2006,2,28))
    @test interval("this month")==(Date(2006,7,1),Date(2006,7,26))
    @test interval("last week")==(Date(2006,7,12),Date(2006,7,25))
    @test interval("last Saturday")==(Date(2006,7,22),Date(2006,7,22))
    @test interval("last Wednesday")==(Date(2006,7,19),Date(2006,7,19))   # not the publication day itself
    @test interval("last weekend")==(Date(2006,7,22),Date(2006,7,23))
    for raw in ("1980","last summer","a week later","the Christmas freeze","Hurricane Katrina","last July")
        @test isnothing(interval(raw))                                    # history and named events stay unresolved
    end
    frame(id,b,e)=Dict{String,Any}("episode_id"=>id,"event_id"=>id*"r","partition"=>"development","begin_date"=>b,"end_date"=>e,
        "administrative_type"=>"C","administrative_name"=>"KERN","timezone_as_reported"=>"PST","begin_location"=>nothing,"end_location"=>nothing)
    frames=[frame("heat","2006-07-16","2006-07-27"),frame("old","2006-05-01","2006-05-02"),frame("later","2006-07-27","2006-07-28")]
    record(date)=Dict("place"=>Dict("as_written"=>"Kern County"),"date"=>Dict("as_written"=>date))
    g=Dict("bakersfield"=>Set(["kern"]))
    unstated=propose_episodes_v3(record(nothing),frames,g,pub;county_mentions=true,date_rules="v3")
    @test [p["episode_id"] for p in unstated["proposals"]]==["heat"]      # overlap; 'later' begins after the window
    @test only(only(unstated["proposals"])["source_rows"])["date_relation"]=="claim_date_inside_reference_interval"
    @test isempty(propose_episodes_v3(record(nothing),frames,g,pub;county_mentions=true)["proposals"])  # default rules unchanged
    @test isempty(propose_episodes_v3(record("1980"),frames,g,pub;county_mentions=true,date_rules="v3")["proposals"])
end
@testset "Census places only when written capitalised (link proposals v7)" begin
    g=Dict("vineyard"=>Set(["sacramento"]),"simi valley"=>Set(["ventura"]),"la conchita"=>Set(["ventura"]),"lake of the woods"=>Set(["kern"]))
    names(place;kw...)=[p["place_name"] for p in gazetteer_places(place,g;kw...)]
    @test names("Giumarra vineyard")==["vineyard"]                         # default unchanged
    @test isempty(names("Giumarra vineyard";capitalised_places=true))
    @test names("Vineyard";capitalised_places=true)==["vineyard"]
    @test names("north of Simi Valley";capitalised_places=true)==["simi valley"]
    @test isempty(names("the simi valley floor";capitalised_places=true))
    @test names("La Conchita";capitalised_places=true)==["la conchita"]
    @test names("Lake of the Woods";capitalised_places=true)==["lake of the woods"]
    @test names("SIMI VALLEY";capitalised_places=true)==["simi valley"]
end
@testset "GeoNames places and standalone names (link proposals v8)" begin
    dir=mktempdir()
    table=joinpath(dir,"US.txt"); admin2=joinpath(dir,"admin2Codes.txt")
    row(id,name,ascii,class,code,a1,a2)=join([id,name,ascii,"","0","0",class,code,"US","",a1,a2,"","","0","","0","America/Los_Angeles","2026-01-01"],'\t')
    write(table,join([row(1,"La Conchita","La Conchita","P","PPL","CA","111"),row(2,"Gulf","Gulf","P","PPL","CA","029"),
        row(3,"Cajon Pass","Cajon Pass","T","GAP","CA","071"),row(4,"Ortega","Ortega","P","PPL","CA","083"),
        row(5,"Feather River","Feather River","H","STM","CA","115"),row(6,"Southern California","Southern California","L","RGN","CA",""),
        row(7,"Reno","Reno","P","PPL","NV","031"),row(8,"Cañada","Canada","P","PPL","CA","083")],'\n')*'\n')
    write(admin2,"US.CA.111\tVentura County\tVentura County\t1\nUS.CA.029\tKern County\tKern County\t2\nUS.CA.071\tSan Bernardino County\tSan Bernardino County\t3\nUS.CA.083\tSanta Barbara County\tSanta Barbara County\t4\nUS.NV.031\tWashoe County\tWashoe County\t5\n")
    g=load_geonames(table,admin2)
    @test g["la conchita"]==Set(["ventura"]) && g["cajon pass"]==Set(["san bernardino"])
    @test !haskey(g,"feather river") && !haskey(g,"southern california") && !haskey(g,"reno")  # water, no county, other state
    @test haskey(g,"canada")                                                                 # ASCII name kept
    names(p)=[x["place_name"] for x in gazetteer_places(p,g;capitalised_places=true,proper_noun_boundaries=true)]
    @test names("La Conchita")==["la conchita"] && names("near Cajon Pass")==["cajon pass"]
    @test isempty(names("Gulf Coast")) && isempty(names("Ortega Highway"))
    @test names("Gulf, Ortega")==["gulf","ortega"]                                           # punctuation separates names
    @test [x["place_name"] for x in gazetteer_places("Gulf Coast",g)]==["gulf"]               # default unchanged
end
@testset "Regional names resolve to counties and rank below places (link proposals v10)" begin
    known=Set(["imperial","kern","los angeles","orange","riverside","san bernardino","san diego","san luis obispo","santa barbara","ventura",
        "alameda","contra costa","marin","napa","san francisco","san mateo","santa clara","solano","sonoma","fresno","kings","madera","merced","san joaquin","stanislaus","tulare","yuba"])
    regions=load_regions(joinpath(@__DIR__,"..","config","regions","california-v1.toml"),known)
    @test regions["southern california"]==regions["southland"] && length(regions["southern california"])==10
    @test regions["northern california"]==setdiff(known,regions["southern california"])        # complement within the state
    @test regions["the state"]==known && regions["inland empire"]==Set(["riverside","san bernardino"])
    @test_throws ErrorException load_regions(joinpath(@__DIR__,"..","config","regions","california-v1.toml"),Set(["kern"]))  # unknown counties
    gazetteer=Dict("rancho cucamonga"=>Set(["san bernardino"]))
    places=gazetteer_places("Rancho Cucamonga and other parts of Southern California",gazetteer;regions)
    @test [p["region"] for p in places]==[false,true]
    @test only(gazetteer_places("Southern California",gazetteer;regions))["counties"]==sort(collect(regions["southern california"]))
    @test isempty(gazetteer_places("California 1",gazetteer;regions))                        # a road, not the state
    @test isempty(gazetteer_places("Southern California",gazetteer))                         # without the table: unchanged
    frame(id,county)=Dict{String,Any}("episode_id"=>id,"event_id"=>id*"r","partition"=>"development","begin_date"=>"2003-10-25","end_date"=>"2003-10-31",
        "administrative_type"=>"C","administrative_name"=>county,"timezone_as_reported"=>"PST","begin_location"=>nothing,"end_location"=>nothing)
    record(place)=Dict("place"=>Dict("as_written"=>place),"date"=>Dict("as_written"=>nothing))
    proposal=propose_episodes_v3(record("Rancho Cucamonga and other parts of Southern California"),[frame("old","SAN BERNARDINO"),frame("cedar","SAN DIEGO")],
        gazetteer,"2003-10-28T07:00:00";date_rules="v3",regions)
    relation(id)=only(only(filter(p->p["episode_id"]==id,proposal["proposals"]))["source_rows"])["place_relation"]
    @test relation("old")=="census_place_in_county_extent_unverified"                        # the specific place wins
    @test relation("cedar")=="region_in_county_extent_unverified"                            # reached only through the region
end
