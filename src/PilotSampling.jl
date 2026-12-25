# Store locators and lengths, never millions of full articles in memory.
struct Locator
    file::Int32
    line::Int32
    collection::Int8
    words::Int32
end

const Stratum = Tuple{String,Int}
const COLLECTIONS = ("3dlnews2","media_storms")

function article_id(collection, r)
    # Same distinctions as the cleaning step, with the corpus namespace.
    fields = (collection,r.state,r.city,r.source,r.date,r.url,r.title,r.content)
    bytes2hex(sha256(join(fields,'\0')))
end

function news_files(repo)
    files = Tuple{Int,String}[]
    for (i,collection) in enumerate(COLLECTIONS)
        folder = destination(repo,"data/clean/news/$collection")
        for name in readdir(folder)
            endswith(name,".jsonl.gz") && push!(files,(i,destination(folder,name)))
        end
    end
    files
end

function frame(files, prior)
    strata = Dict{Stratum,Vector{Locator}}()
    excluded = Set{String}()
    observed = Dict{Stratum,Int}()
    for (file,(collection,path)) in enumerate(files)
        line = 0
        NewsCleaning.eachrecord(path) do r, _
            line += 1
            stratum = (String(r.state),year(Date(r.date)))
            observed[stratum] = get(observed,stratum,0)+1
            if !isempty(prior)
                id = article_id(COLLECTIONS[collection],r)
                if id in prior
                    push!(excluded,id)
                    return
                end
            end
            words = count(_->true,eachsplit(r.content))
            push!(get!(Vector{Locator},strata,stratum),Locator(file,line,collection,words))
        end
    end
    strata, excluded, observed
end

# Reserve one article for later work where possible. A singleton is eligible
# for the pilot because every populated state-year receives one initial draw.
function quotas(sizes, n)
    capacity = max.(1,sizes .- 1)
    length(sizes) <= n <= sum(capacity) || error("Infeasible sample size for the eligible strata")
    q = ones(Int,length(sizes))
    while sum(q) < n
        remaining = n-sum(q)
        open_sizes = [q[i]<capacity[i] ? sz : 0 for (i,sz) in enumerate(sizes)]
        cumulative = round.(Int, remaining .* cumsum(open_sizes) .// sum(open_sizes))
        q .= min.(capacity, q .+ diff([0;cumulative]))
    end
    q
end

function stratified(rng, strata, n)
    keys_sorted = sort!(collect(keys(strata)))
    allocation = quotas([length(strata[k]) for k in keys_sorted],n)
    chosen = NamedTuple[]
    for (key,number) in zip(keys_sorted,allocation)
        rows = strata[key]
        total = length(rows)
        boundaries = quantile([r.words for r in rows],[0.25,0.50,0.75])
        quartile(r) = searchsortedfirst(boundaries,r.words)
        ordered = shuffle(rng,rows)
        sort!(ordered; by=r->(r.collection,quartile(r)),alg=MergeSort)
        start = rand(rng,0:total-1)
        for j in 0:number-1
            r = ordered[1+div(start+j*total,number)]
            push!(chosen,(; locator=r, key, quartile=quartile(r), probability=number/total))
        end
    end
    chosen
end

function block_draw(rng, sample, indices, block)
    length(indices)%block == 0 || error("Incomplete nested block")
    order = shuffle(rng,indices)
    sort!(order;by=i->(sample[i].key,sample[i].locator.collection,sample[i].quartile),alg=MergeSort)
    [rand(rng,group) for group in Iterators.partition(order,block)]
end

function sample_news(repo, rng, prior; n=4096, validate_counts=true)
    files = news_files(repo)
    if validate_counts
        expected = Dict((String(r.state),r.year)=>r.articles for r in
            CSV.File(destination(repo,"data/coverage/state_year.csv")) if r.articles>0)
    end
    strata, excluded, observed = frame(files,prior)
    if validate_counts
        observed==expected || error("Clean news frame differs from state-year coverage inventory")
    end
    sample = stratified(rng,strata,n)
    families = block_draw(rng,sample,collect(1:n),16)
    detailed = block_draw(rng,sample,families,4)
    wanted = Dict((s.locator.file,s.locator.line)=>i for (i,s) in enumerate(sample))
    articles = Vector{Row}(undef,n)
    for (file,(collection,path)) in enumerate(files)
        any(s->s.locator.file==file,sample) || continue
        line = 0
        NewsCleaning.eachrecord(path) do r, _
            line += 1
            i = get(wanted,(file,line),0)
            i==0 && return
            s = sample[i]
            id = article_id(COLLECTIONS[collection],r)
            id in prior && error("Prior article returned")
            text = isempty(strip(r.title)) ? String(r.content) : r.title*"\n\n"*r.content
            articles[i] = Row("article_id"=>id,"content"=>text,"collection"=>COLLECTIONS[collection],
                "state"=>r.state,"date"=>r.date,"source"=>r.source,"words"=>s.locator.words,
                "quartile"=>s.quartile,"inclusion_probability"=>s.probability,
                "family"=>i in families,"detailed"=>i in detailed)
        end
    end
    allunique([a["article_id"] for a in articles]) || error("Duplicate pilot article")
    articles, sort!(collect(excluded))
end
