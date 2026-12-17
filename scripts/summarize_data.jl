#!/usr/bin/env julia
using Dates, JSON3, SHA, TOML
include(joinpath(@__DIR__, "..", "src", "CorpusArchives.jl"))
using .CorpusArchives

const TextHash = NTuple{4,UInt64}
texthash(text) = let words = reinterpret(UInt64, sha256(text))
    ntuple(i -> words[i], 4)
end

struct WireRecord
    article::String
    dates::Vector{String}
    newspaper_metadata::Vector{Dict{String,Any}}
end
JSON3.StructTypes.StructType(::Type{WireRecord}) = JSON3.StructTypes.Struct()

const STATE_NAMES = split("Alabama|Alaska|Arizona|Arkansas|California|Colorado|Connecticut|Delaware|Florida|Georgia|Hawaii|Idaho|Illinois|Indiana|Iowa|Kansas|Kentucky|Louisiana|Maine|Maryland|Massachusetts|Michigan|Minnesota|Mississippi|Missouri|Montana|Nebraska|Nevada|New Hampshire|New Jersey|New Mexico|New York|North Carolina|North Dakota|Ohio|Oklahoma|Oregon|Pennsylvania|Rhode Island|South Carolina|South Dakota|Tennessee|Texas|Utah|Vermont|Virginia|Washington|West Virginia|Wisconsin|Wyoming|District of Columbia", '|')
const STATE_CODES = split("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC")
const STATES = Dict(replace(lowercase(name), r"[^a-z]"=>"")=>code for (name,code) in zip(STATE_NAMES,STATE_CODES))
for code in STATE_CODES; STATES[lowercase(code)] = code; end
for (name,code) in ["ala"=>"AL","ariz"=>"AZ","ark"=>"AR","calif"=>"CA","colo"=>"CO","conn"=>"CT","fla"=>"FL","ill"=>"IL","ind"=>"IN","kans"=>"KS","kan"=>"KS","mass"=>"MA","mich"=>"MI","minn"=>"MN","miss"=>"MS","mont"=>"MT","nebr"=>"NE","neb"=>"NE","nev"=>"NV","okla"=>"OK","ore"=>"OR","oreg"=>"OR","penn"=>"PA","tenn"=>"TN","tex"=>"TX","wash"=>"WA","wisc"=>"WI","wis"=>"WI","wyo"=>"WY"]
    STATES[name] = code
end
statecode(value) = get(STATES,replace(lowercase(string(value)),r"[^a-z]"=>""),"")
cleanlabel(value) = isnothing(value) || ismissing(value) ? "" : replace(string(value),r"^[\s\(\)'\",]+|[\s\(\)'\",]+$"=>"")
csvcell(value) = isnothing(value) ? "" : "\"" * replace(string(value),'"'=>"\"\"") * "\""
function writecsv(path,header,rows)
    mkpath(dirname(path))
    open(path,"w") do io
        println(io,join(header,','))
        for row in rows; println(io,join(csvcell.(row),',')); end
    end
end
function parsedate(value,format=nothing)
    try
        isnothing(format) ? Date(string(value)) : Date(string(value),format)
    catch
        nothing
    end
end
function merge_place!(places,id,metadata)
    place=get!(places,id,Dict("source_id"=>id,"title"=>"","state"=>"","city"=>"","languages"=>""))
    title_value=get(metadata,"title",get(metadata,"newspaper_title",""))
    title=isnothing(title_value) ? "" : string(title_value)
    isempty(place["title"])&&!isempty(title)&&(place["title"]=cleanlabel(title))
    supplied_state=statecode(cleanlabel(get(metadata,"state",get(metadata,"newspaper_state",""))))
    state_candidates=Set{String}(split(get(place,"_states",""),';';keepempty=false))
    isempty(supplied_state)||push!(state_candidates,supplied_state)
    isempty(place["state"])&&!isempty(supplied_state)&&(place["state"]=supplied_state)
    city=cleanlabel(get(metadata,"city",get(metadata,"newspaper_city","")))
    if !isempty(city)&&!occursin(r"['\"],\s*['\"]",city)&&isempty(place["city"])
        place["city"]=city
    end
    for match in eachmatch(r"\(([^()]+),\s*([^(),]+)\)",title)
        code=statecode(match[2])
        isempty(code)&&continue
        push!(state_candidates,code)
        isempty(place["state"])&&(place["state"]=code)
        place["state"]==code&&isempty(place["city"])&&(place["city"]=strip(match[1]))
    end
    dbpedia=get(metadata,"dbpedia_ids",[])
    dbpedia isa AbstractVector || (dbpedia=[])
    if length(dbpedia)==1
        label=replace(string(first(dbpedia)),"%2C"=>",","%20"=>" ","_"=>" ")
        parts=split(label,',')
        if length(parts)==2
            code=statecode(parts[2])
            if !isempty(code)
                push!(state_candidates,code)
                isempty(place["state"])&&(place["state"]=code)
                place["state"]==code&&isempty(place["city"])&&(place["city"]=strip(parts[1]))
            end
        end
    end
    languages=get(metadata,"languages",get(metadata,"language",[]))
    if languages isa AbstractVector && !isempty(languages)
        place["languages"]=join(sort(unique(string.(languages))),';')
    end
    place["_states"]=join(sort(collect(state_candidates)),';')
    if length(state_candidates)>1
        place["state"]="";place["city"]=""
    end
    place
end
function main(args; output_directory=nothing, write_readme=true)
    length(args) in (1,2)||error("Usage: julia --project=. scripts/summarize_data.jl DATA_ROOT")
    length(args)==2&&write_readme&&error("Partial decoded inputs are restricted to isolated format checks; published coverage requires every annual file")
    root=abspath(args[1]); repo=dirname(@__DIR__); output=isnothing(output_directory) ? joinpath(repo,"data/coverage") : abspath(output_directory)
    startswith(output,repo*"/")||error("Coverage output must stay inside the repository")
    registry=TOML.parsefile(joinpath(repo,"data/sources.toml"))
    entries=Dict(e["id"]=>e for e in registry["collections"])
    function sourcefiles(id)
        manifest=TOML.parsefile(joinpath(repo,entries[id]["manifest"]))
        [joinpath(root,file["path"]) for file in manifest["files"]]
    end
    american_files=sourcefiles("american_stories")
    wire_files=sourcefiles("newswire")
    length(args)==2 || all(isfile,american_files) || error("American Stories download is incomplete; see data/local/news-download.toml")
    length(args)==2 || all(isfile,wire_files) || error("Newswire download is incomplete; see data/local/news-download.toml")
    places=Dict{String,Dict{String,String}}(); paired=Dict{Tuple{String,Date},Int}()
    american_counts=Dict{String,Int}()
    american_hashes=Set{TextHash}(); wire_hashes=Set{TextHash}()
    american_records=0;american_empty=0;american_undated=0;scan_count=0
    function process_scan(path, payload)
        row=JSON3.read(payload);scan_count+=1
        metadata=get(row,:lccn,Dict()); scan=get(row,:scan,Dict())
        file_id=match(r"^\d{4}-\d{2}-\d{2}_p[^_]+_((?:sn)?\d{8,10})_",basename(path))
        id=isnothing(file_id) ? string(get(scan,:lccn,get(metadata,:lccn,""))) : String(file_id[1])
        id=="nothing"&&(id="")
        if isempty(id)
            found=match(r"(?:^|_)(sn\d{8})(?:_|$)",string(get(row,:id,basename(path))))
            isnothing(found)||(id=found[1])
        end
        merge_place!(places,id,Dict(string(k)=>v for (k,v) in pairs(metadata)))
        date=parsedate(get(get(row,:edition,Dict()),:date,get(scan,:date,"")))
        for article in get(row,Symbol("full articles"),[])
            american_records+=1
            american_counts[id]=get(american_counts,id,0)+1
            isnothing(date)&&(american_undated+=1)
            supplied_text=get(article,:article,"")
            text=supplied_text isa AbstractString ? String(supplied_text) : ""
            if isempty(strip(text));american_empty+=1;continue;end
            push!(american_hashes,texthash(text))
            isnothing(date)&&continue
            key=(id,date);paired[key]=get(paired,key,0)+1
        end
    end
    if length(args)==2
        for path in readdir(abspath(args[2]);join=true)
            endswith(path,".json") && process_scan(path,read(path))
        end
    else
        for path in american_files
            foreach_json_member(process_scan,path)
            println("Counted American Stories ",basename(path));flush(stdout)
        end
    end
    println("American Stories: ",american_records," records in ",scan_count," scans");flush(stdout)
    source_rows=Vector{Any}[]; state_groups=Dict();city_groups=Dict()
    source_observations=Dict{String,Vector{Tuple{Date,Int}}}()
    as_dates=Set{Date}();state_days=Set();city_days=Set();source_days=Set()
    missing_state=0;missing_city=0
    for ((id,date),count) in paired
        push!(get!(source_observations,id,Tuple{Date,Int}[]),(date,count))
        place=places[id];state=place["state"];city=place["city"]
        push!(as_dates,date);isempty(id)||push!(source_days,(id,date))
        if isempty(state);missing_state+=count;else;push!(state_days,(state,date));end
        if isempty(state)||isempty(city);missing_city+=count;else;push!(city_days,(state,lowercase(city),date));end
        statekey=(state,year(date))
        group=get!(state_groups,statekey,Dict("records"=>0,"dates"=>Set{Date}(),"sources"=>Set{String}()))
        group["records"]+=count;push!(group["dates"],date);isempty(id)||push!(group["sources"],id)
        if !isempty(state)&&!isempty(city)
            citykey=(state,lowercase(city),year(date))
            group=get!(city_groups,citykey,Dict("city"=>city,"records"=>0,"dates"=>Set{Date}(),"sources"=>Set{String}()))
            group["records"]+=count;push!(group["dates"],date);isempty(id)||push!(group["sources"],id)
        end
    end
    missing_state=sum((count for (id,count) in american_counts if isempty(places[id]["state"]));init=0)
    missing_city=sum((count for (id,count) in american_counts if isempty(places[id]["state"])||isempty(places[id]["city"]));init=0)
    for id in sort(collect(keys(places)))
        p=places[id];observations=get(source_observations,id,Tuple{Date,Int}[])
        dates=first.(observations)
        push!(source_rows,Any["american_stories",id,p["title"],p["state"],p["city"],p["languages"],get(american_counts,id,0),isempty(dates) ? nothing : minimum(dates),isempty(dates) ? nothing : maximum(dates),length(dates),"paired_issue_dates"])
    end
    println("Reading Newswire");flush(stdout)
    wire_records=0;wire_undated=0
    wire_dates=Set{Date}();wire_ids=Set{String}();wire_places=Dict{String,Dict{String,String}}();wire_counts=Dict{String,Int}();wire_empty=0
    for path in wire_files
        isfile(path) || continue
        wires=JSON3.read(read(path,String),Vector{WireRecord})
        wire_records+=length(wires)
        for wire in wires
        if isempty(strip(wire.article));wire_empty+=1;else;push!(wire_hashes,texthash(wire.article));end
        dated=false
        for raw in wire.dates
            date=parsedate(raw,dateformat"u-d-y")
            if !isnothing(date);push!(wire_dates,date);dated=true;end
        end
        dated||(wire_undated+=1)
        record_ids=Set{String}()
        for metadata in wire.newspaper_metadata
            for match in eachmatch(r"\b(?:sn\d{8}|\d{8})\b",string(get(metadata,"lccn","")))
                id=String(match.match);push!(wire_ids,id);push!(record_ids,id)
                if haskey(places,id)
                    wire_places[id]=copy(places[id])
                end
                merge_place!(wire_places,id,metadata)
            end
        end
        for id in record_ids;wire_counts[id]=get(wire_counts,id,0)+1;end
        end
        println("Counted Newswire ",basename(path));flush(stdout)
    end
    for id in sort(collect(wire_ids))
        p=wire_places[id]
        push!(source_rows,Any["newswire",id,p["title"],p["state"],p["city"],p["languages"],get(wire_counts,id,0),nothing,nothing,nothing,"outlets_and_dates_unpaired"])
    end
    as_sources=Set(id for (id,count) in american_counts if !isempty(id))
    wire_states=Set(p["state"] for p in values(wire_places) if !isempty(p["state"]))
    wire_cities=Set((p["state"],lowercase(p["city"])) for p in values(wire_places) if !isempty(p["state"])&&!isempty(p["city"]))
    summary_rows=[
        Any["american_stories","CC-BY-4.0",american_records,american_records-american_empty,length(american_hashes),length(as_sources),minimum(as_dates),maximum(as_dates),length(as_dates),length(Set(first.(state_days))),length(Set((s,c) for (s,c,d) in city_days)),length(source_days),length(state_days),length(city_days),missing_state,missing_city,american_undated,"paired_issue_dates"],
        Any["newswire","CC-BY-4.0",wire_records,wire_records-wire_empty,length(wire_hashes),length(wire_ids),minimum(wire_dates),maximum(wire_dates),length(wire_dates),length(wire_states),length(wire_cities),nothing,nothing,nothing,nothing,nothing,wire_undated,"outlets_and_dates_unpaired"]
    ]
    writecsv(joinpath(output,"corpora.csv"),["corpus","analysis_licence","text_records","nonempty_text_records","distinct_exact_texts","newspaper_ids","first_publication_date","last_publication_date","observed_publication_days","publication_states","publication_places","source_days","state_days","city_days","records_without_state","records_without_city","records_without_date","date_geography_link"],summary_rows)
    writecsv(joinpath(output,"sources.csv"),["corpus","source_id","source_title","state","city","bibliographic_languages","text_record_references","first_publication_date","last_publication_date","observed_publication_days","date_geography_link"],source_rows)
    state_rows=[Any["american_stories",state,year,group["records"],length(group["sources"]),minimum(group["dates"]),maximum(group["dates"]),length(group["dates"])] for ((state,year),group) in sort(collect(state_groups);by=first)]
    writecsv(joinpath(output,"states.csv"),["corpus","state","year","text_records","newspaper_ids","first_publication_date","last_publication_date","observed_publication_days"],state_rows)
    city_rows=[Any["american_stories",state,group["city"],year,group["records"],length(group["sources"]),minimum(group["dates"]),maximum(group["dates"]),length(group["dates"])] for ((state,city,year),group) in sort(collect(city_groups);by=first)]
    writecsv(joinpath(output,"cities.csv"),["corpus","state","city","year","text_records","newspaper_ids","first_publication_date","last_publication_date","observed_publication_days"],city_rows)
    overlap=count(hash->hash in american_hashes,wire_hashes)
    totals=Dict("generated_at_utc"=>string(now(UTC))*"Z","text_records"=>american_records+wire_records,"nonempty_text_records"=>american_records-american_empty+wire_records-wire_empty,"distinct_exact_texts"=>length(american_hashes)+length(wire_hashes)-overlap,"newspaper_ids"=>length(union(as_sources,wire_ids)),"observed_publication_days"=>length(union(as_dates,wire_dates)),"first_publication_date"=>string(minimum(union(as_dates,wire_dates))),"last_publication_date"=>string(maximum(union(as_dates,wire_dates))),"paired_source_days"=>length(source_days),"paired_state_days"=>length(state_days),"paired_city_days"=>length(city_days),"paired_coverage_corpus"=>"american_stories","exact_text_overlap_between_corpora"=>overlap,"source_manifest_sha256"=>Dict(e["id"]=>e["manifest_sha256"] for e in registry["collections"]))
    open(joinpath(output,"totals.toml"),"w") do io
        totals["records_without_date"]=american_undated+wire_undated
        TOML.print(io,totals;sorted=true)
    end
    if write_readme
        number(value)=replace(string(value),r"\B(?=(\d{3})+(?!\d))"=>",")
        display(value)=isnothing(value) ? "—" : value isa Integer ? number(value) : string(value)
        open(joinpath(repo,"data/README.md"),"w") do io
            println(io,"# Data inputs and coverage\n")
            println(io,"Raw inputs are stored in `data/raw/`. Local caches and logs are in `data/local/`. Both directories are ignored by Git. Published files contain source references, checksums and aggregate counts.\n")
            println(io,"## Research-use permissions\n")
            println(io,"| Input | Basis for research use | Source |\n|---|---|---|")
            println(io,"| NOAA Storm Events | US federal public-domain data | [NCEI](https://www.ncei.noaa.gov/access/storm-events-database/) |")
            println(io,"| American Stories | CC BY 4.0 dataset licence | [Dataset terms](https://huggingface.co/datasets/dell-research-harvard/AmericanStories#licensing-information) |")
            println(io,"| Newswire | CC BY 4.0 dataset licence | [Dataset terms](https://huggingface.co/datasets/dell-research-harvard/newswire#licensing-information) |\n")
            println(io,"American Stories uses public-domain newspaper scans from Chronicling America; Newswire describes its source wire articles as public domain. Credit the corpus authors under their linked CC BY 4.0 terms. [Excluded inputs](excluded.csv) have no verified research-use basis for the acquired copy or lack the required article structure.\n")
            println(io,"## Measured local news coverage\n")
            println(io,"Counts below use every record in every annual file listed in the full-period manifests: ",entries["american_stories"]["period"]," for American Stories and ",entries["newswire"]["period"]," for Newswire. Dates in the tables come from the records themselves.\n")
            println(io,"| Corpus | Article/text records | Newspaper IDs | Publication dates | Observed days | State-days | City-days |\n|---|---:|---:|---|---:|---:|---:|")
            for row in summary_rows
                name=row[1]=="american_stories" ? "American Stories" : "Newswire"
                println(io,"| ",name," | ",display(row[3])," | ",display(row[6])," | ",row[7],"–",row[8]," | ",display(row[9])," | ",display(row[13])," | ",display(row[14])," |")
            end
            println(io,"\n**Totals:** ",number(totals["text_records"])," article/text records, including ",number(totals["nonempty_text_records"])," with nonempty text; ",number(totals["distinct_exact_texts"])," distinct exact texts; ",number(totals["newspaper_ids"])," newspaper identifiers; ",number(totals["observed_publication_days"])," distinct publication dates. Known paired coverage contains ",number(totals["paired_source_days"])," newspaper-days, ",number(totals["paired_state_days"])," state-days and ",number(totals["paired_city_days"])," city-days.\n")
            println(io,"American Stories counts associated article units supplied by the corpus; Newswire counts wire-story records. Distinct exact texts use SHA-256 of the unchanged text. Differently transcribed or rewritten copies remain distinct, so their total does not establish the number of independent stories.\n")
            println(io,"A **source-day** is one newspaper identifier and publication date with retained text. A **state-day** or **city-day** is one publication place and date with retained text, counted once across newspapers. Places come from bibliographic metadata. Newswire supplies separate outlet and date lists, so its joint place/day counts remain blank.\n")
            println(io,"## Paired state coverage\n")
            println(io,"| State | Year | Article records | Newspaper IDs | Observed publication days |\n|---|---:|---:|---:|---:|")
            for state in sort(unique(row[2] for row in state_rows))
                rows=filter(row->row[2]==state,state_rows)
                state_sources=Set(id for ((id,date),count) in paired if places[id]["state"]==state)
                println(io,"| ",isempty(state) ? "Unresolved" : state," | ",minimum(row[3] for row in rows),"–",maximum(row[3] for row in rows)," | ",number(sum(row[4] for row in rows))," | ",number(length(state_sources))," | ",number(sum(row[8] for row in rows))," |")
            end
            println(io,"\nAmerican Stories has ",number(missing_state)," records with unresolved state, ",number(missing_city)," with unresolved city and ",number(american_undated)," without a parseable date. Newswire has ",number(wire_undated)," records without a parseable date. These remain in text totals. Conflicting publication states remain unresolved.\n")
            println(io,"## Tables and retrieval\n")
            println(io,"- [Per-corpus totals](coverage/corpora.csv) and [combined totals](coverage/totals.toml)\n- [Newspaper/source inventory](coverage/sources.csv)\n- [State/year coverage](coverage/states.csv)\n- [City/year coverage](coverage/cities.csv)\n- [Active source registry](sources.toml) and [acquisition manifests](manifests)\n")
            println(io,"The NOAA copy contains ",entries["noaa"]["files"]," files: 231 annual CSV archives for 1950–2026 and three format documents; the latest year is partial. Its event-type coverage changes over time.\n")
            println(io,"Run from the repository root. All outputs stay inside this directory tree.\n\n```bash\nmkdir -p data/raw data/local/tmp data/local/julia-depot\nexport TMPDIR=\"\$PWD/data/local/tmp\"\nexport JULIA_DEPOT_PATH=\"\$PWD/data/local/julia-depot\"\njulia scripts/download_news.jl 4 > data/local/news-download.log 2>&1\njulia --project=. scripts/summarize_data.jl data/raw > data/local/coverage.log 2>&1\n```\n\nDownloads resume from verified annual files and partial transfers. Progress is recorded in `data/local/news-download.toml`.")
        end
    end
    println("Coverage tables written to data/coverage/.")
end

abspath(PROGRAM_FILE)==(@__FILE__)&&main(ARGS)
