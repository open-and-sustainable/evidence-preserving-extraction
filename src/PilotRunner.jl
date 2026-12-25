# Only the live adapter talks to Ollama. The synthetic suite supplies a fake adapter.
mutable struct Live{T,F}
    servers::Vector{RunStore}
    routes::Dict{String,RunStore}
    active::Union{Nothing,Row}
    version::String
    gpu::T
    request::F
end

function Live(servers; gpu=sample_gpu)
    routes = Dict{String,RunStore}()
    versions = String[]
    for server in servers
        tags = try
            api(server,"/api/tags","inventory")
        catch err
            err isa Downloads.RequestError || rethrow()
            continue
        end
        push!(versions,api(server,"/api/version","version")["version"])
        for model in tags["models"]
            get!(routes,model["digest"],server)
        end
    end
    isempty(versions) && error("No local Ollama endpoint is available")
    allequal(versions) || error("Mismatched Ollama runtime versions")
    Live(unique(collect(values(routes))),routes,nothing,first(versions),gpu,api)
end

function check_resident(model,s)
    model["digest"] == s["model_digest"] || error("digest_mismatch")
    model["context_length"] == s["window"] || error("window_mismatch")
    q = uppercase(model["details"]["quantization_level"])
    # The pinned HF manifests were verified by their GGUF digests.
    (q == s["format"] || (q in ("","UNKNOWN") && startswith(s["model"],"hf.co/"))) ||
        error("format_mismatch")
    model["size"] > 0 && model["size_vram"] == model["size"] || error("cpu_offload")
    nothing
end

function release!(live::Live)
    s = live.active
    isnothing(s) && return
    server = live.routes[s["model_digest"]]
    models = live.request(server,"/api/ps","before-release")["models"]
    if any(m -> m["digest"]==s["model_digest"],models)
        live.request(server,"/api/generate","release";payload=Row("model"=>s["model"],"keep_alive"=>0))
        for _ in 1:120
            isempty(live.request(server,"/api/ps","release-state")["models"]) && break
            sleep(0.25)
        end
        isempty(live.request(server,"/api/ps","released")["models"]) ||
            error("Model still resident after release")
    end
    live.active = nothing
end

function activate!(live::Live,s,dir)
    same = !isnothing(live.active) && live.active["condition"] == s["condition"]
    if !same
        release!(live)
        for endpoint in live.servers
            isempty(live.request(endpoint,"/api/ps","before-load")["models"]) ||
                error("Another model is running. Stop the pilot and resume once the endpoints are free.")
        end
    end
    server = live.routes[s["model_digest"]]
    store = RunStore(server.root,dir,server.base_url)
    idle = live.gpu(store)
    elapsed = 0.0
    if !same
        live.active = s
        payload = Row("model"=>s["model"],"keep_alive"=>"5m","options"=>options(s,1))
        elapsed = @elapsed live.request(store,"/api/generate","load";payload)
    end
    models = live.request(store,"/api/ps","loaded")["models"]
    length(models)==1 || error("model_not_resident")
    resident = only(models)
    check_resident(resident,s)
    meta = Row("actual_window"=>resident["context_length"], "model_digest"=>resident["digest"],
               "gpu_placement"=>"full","resident_bytes"=>resident["size_vram"],
               "runtime"=>live.version, "load_seconds"=>elapsed)
    same || (meta["idle_bytes"]=[d["used_mib"]*2^20 for d in idle["gpus"]])
    store,meta
end

function infer!(live::Live,s,dir,request,meta)
    store,loaded = activate!(live,s,dir)
    merge!(meta,loaded)
    samples = [live.gpu(store)]
    execution = get!(meta,"execution",Row("mode"=>"serial"))
    begin_chat!(live.gpu,execution,first(samples),loaded["resident_bytes"])
    meta["sample_interval_ms"] = 250
    timer = Timer(0.25;interval=0.25)
    observer = @async try
        while isopen(timer)
            wait(timer)
            push!(samples,live.gpu(store))
        end
    catch err
        err isa EOFError || rethrow()
    end
    start = time_ns()
    execution["start_utc"] = string(now(UTC))
    response = try
        live.request(store,"/api/chat","chat";payload=request)
    finally
        meta["seconds"] = (time_ns()-start)/1e9
        execution["end_utc"] = string(now(UTC))
        end_chat!(live.gpu)
        close(timer)
        fetch(observer)
        push!(samples,live.gpu(store))
        meta["gpu_samples"] = samples
    end
    models = live.request(store,"/api/ps","after")["models"]
    length(models)==1 || error("model_not_resident")
    check_resident(only(models),s)
    response
end

begin_chat!(gpu,execution,sample,resident_bytes) = nothing
end_chat!(gpu) = nothing

# Translate only complete value-passage pairs. Never infer a value from its
# passage or carry an unlinked mention across to a damage record.
exact_keys(x,names) = x isa AbstractDict && length(x)==length(names) && all(k->haskey(x,k),names)
valid_pair(x) = all(k->ResultAnalysis.nonblank(x[k]),VALUE_KEYS)

function decode_answer(result,level)
    invalid = Row("status"=>"invalid","reason"=>"schema")
    exact_keys(result,response_keys(level)) || return invalid
    out = Row()
    if level<2
        result["status"] in ("claim","empty","abstention") || return invalid
        out["status"] = result["status"]
    end
    if level>=1
        result["mentions"] isa AbstractVector || return invalid
        mentions = Row[]
        for m in result["mentions"]
            exact_keys(m,MENTION_KEYS) && valid_pair(m) && m["kind"] in ResultAnalysis.MENTIONS ||
                return invalid
            k = m["kind"]
            push!(mentions,Row(k=>m["value"],"evidence"=>Row(k=>m["evidence"])))
        end
        out["mentions"] = mentions
    end
    if level>=2
        items = result["claims"]
        isnothing(items) && return merge(out,Row("status"=>"abstention","claims"=>Row[]))
        items isa AbstractVector || return invalid
        names = ResultAnalysis.FIELDS[1:level]
        claims = Row[]
        for item in items
            exact_keys(item,names) && !isnothing(item["damage"]) || return invalid
            evidence = Row()
            claim = Row("evidence"=>evidence)
            for name in names
                field = item[name]
                isnothing(field) && continue
                exact_keys(field,VALUE_KEYS) && valid_pair(field) || return invalid
                claim[name] = field["value"]
                evidence[name] = field["evidence"]
            end
            push!(claims,claim)
        end
        out["claims"] = claims
        out["status"] = isempty(claims) ? "empty" : "claim"
    end
    ResultAnalysis.parse_answer(out,level).status=="invalid" ? invalid : out
end

function decision!(meta, response, setting, level)
    tokens = get(response,"prompt_eval_count",nothing)
    generated = get(response,"eval_count",nothing)
    tokens isa Integer && tokens>0 && generated isa Integer && generated>=0 ||
        error("missing_token_counts")
    meta["input_tokens"] = tokens
    meta["output_tokens"] = generated
    meta["cached_tokens"] = get(response,"prompt_eval_cached_count",nothing)
    load = get(response,"load_duration",0)/1e9
    meta["load_seconds"] = get(meta,"load_seconds",0.0)+load
    haskey(meta,"seconds") && (meta["seconds"]=max(0.0,meta["seconds"]-load))
    meta["complete_article"] = tokens + OUTPUT <= setting["window"]
    if !meta["complete_article"]
        return Row("status"=>"overflow","reason"=>"output_reserve")
    end
    response["done"] === true || error("interrupted_response")
    get(response,"done_reason","") == "stop" ||
        return Row("status"=>"invalid","reason"=>"incomplete_generation")
    message = response["message"]
    meta["thinking_observed"] = !isempty(get(message,"thinking",""))
    if haskey(response,"thinking_count")
        meta["reasoning_tokens"] = response["thinking_count"]
    end
    result = try
        JSON3.read(message["content"],Row)
    catch err
        err isa InterruptException && rethrow()
        return Row("status"=>"invalid","reason"=>"malformed_json")
    end
    decode_answer(result,level)
end

function classify(err)
    message = lowercase(sprint(showerror,err))
    any(t->occursin(t,message),("exceeds context","context length exceeded","input length exceeds",
        "exceeds the context","prompt too long","exceeds maximum context")) &&
        return Row("status"=>"overflow","reason"=>"input_length","complete_article"=>false)
    for reason in ("digest_mismatch","window_mismatch","cpu_offload","format_mismatch","model_not_resident",
                   "missing_token_counts","interrupted_response")
        occursin(reason,message) && return Row("status"=>"failure","reason"=>reason)
    end
    oom = any(t->occursin(t,message),("out of memory","allocate","cuda error"))
    Row("status"=>"failure","reason"=>oom ? "allocation" : "runtime")
end

function taskpath(dir,i)
    destination(dir,joinpath("calls",lpad(string(div(i,1000)),3,'0'),lpad(string(i),5,'0')))
end

function finished(dir,data,i)
    path = taskpath(dir,i)
    isdir(path) || return nothing
    saved = readrow(destination(path,"result.json"))
    saved["fingerprint"] == data.fingerprint && saved["index"]==i || error("Stale result $i")
    saved["run"]
end

function check_schedule(data,transport)
    all(p->get(p,"version",nothing)==PROMPT_VERSION,data.prompts) ||
        error("Incompatible frozen prompts. Use the matching runner version for this schedule.")
    if transport isa Live
        all(s->haskey(transport.routes,s["model_digest"]),values(data.settings)) ||
            error("A pinned model is unavailable. Check both local inventories.")
    end
end

function execute_call!(dir,data,transport,i)
    path = taskpath(dir,i)
    t = data.tasks[i]
    s = data.settings[t["condition"]]
    a = data.articles[t["article"]]
    level = t["level"]
    request = chat_request(s,a["content"],data.prompts[1+level])
    mktempdir(mkpath(dirname(path))) do tmp
        meta = Row("condition"=>s["condition"],"level"=>level,"position"=>get(t,"position",nothing),
            "inclusion_probability"=>t["probability"],"retries"=>0)
        result = try
            response = infer!(transport,s,tmp,request,meta)
            decision!(meta,response,s,level)
        catch err
            err isa InterruptException && rethrow()
            err isa Downloads.RequestError && rethrow()
            err isa ErrorException || rethrow()
            startswith(err.msg,"Another model") && rethrow()
            write(joinpath(tmp,"error.log"),sprint(showerror,err))
            failure = classify(err)
            if failure["status"]=="failure"
                release!(transport)
            end
            failure
        end
        run = merge(meta,result)
        writejson(joinpath(tmp,"result.json"),(; index=i, fingerprint=data.fingerprint, run))
        mv(tmp,path)
        run
    end
end

function execute!(dir,data,transport)
    check_schedule(data,transport)
    stop = Ref(false)
    run_batch!(dir,data,transport,eachindex(data.tasks),stop)
    stop[] && return
    export_runs(dir,data)
end
