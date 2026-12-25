# Each contiguous group of independent batches can run on disjoint devices.
# Explicit order positions and settings without measurements are barriers.
struct Device
    index::Int
    uuid::String
    free_mib::Int
end

function available_devices()
    rows = readlines(`nvidia-smi --query-gpu=index,uuid,memory.free --format=csv,noheader,nounits`)
    devices = map(rows) do line
        index,uuid,free = strip.(split(line,','))
        Device(parse(Int,index),String(uuid),parse(Int,free))
    end
    allunique([d.index for d in devices]) && allunique([d.uuid for d in devices]) ||
        error("GPU identifiers must be distinct")
    sort!(devices; by=d->(-d.free_mib,d.index))
end

function single_gpu_profiles(repo)
    file = destination(repo,"config/single_gpu.csv")
    Dict((String(r.model),String(r.model_digest),r.window)=>r.resident_mib
         for r in CSV.File(file; strict=true))
end

function eligible_devices(data,task,profiles,devices,local_digests)
    get(task,"position",nothing) == 0 && !get(task,"exclusive",false) || return 0
    s = data.settings[task["condition"]]
    s["model_digest"] in local_digests || return 0
    mib = get(profiles,(s["model"],s["model_digest"],s["window"]),0)
    mib>0 || return 0
    # Measurements are post-load observations. Leave room for inference.
    count(d->d.free_mib >= mib + 2048,devices)
end

# Assign whole conditions in schedule order. Keep both sides of a barrier in
# their original relative order, including on a resume from a sparse run.
function execution_blocks(data,profiles,devices,local_digests)
    length(devices)==2 && devices[1].free_mib>=devices[2].free_mib &&
        devices[1].uuid != devices[2].uuid && devices[1].index != devices[2].index ||
        error("Expected two GPUs ordered by decreasing available memory")
    blocks = Tuple{Vector{Int},Vector{Int}}[]
    left,right = Int[],Int[]
    lanes = Dict{String,Int}()
    for (i,t) in enumerate(data.tasks)
        eligible = eligible_devices(data,t,profiles,devices,local_digests)
        if eligible==0
            if !isempty(left)
                push!(blocks,(left,right))
                left,right = Int[],Int[]
                empty!(lanes)
            end
            if isempty(blocks) || !isempty(last(blocks)[2])
                push!(blocks,(Int[],Int[]))
            end
            push!(last(blocks)[1],i)
        else
            lane = get!(lanes,t["condition"]) do
                (eligible==1 || length(left)<=length(right)) ? 1 : 2
            end
            push!(lane==1 ? left : right,i)
        end
    end
    isempty(left) || push!(blocks,(left,right))
    blocks
end

struct PinnedGPU
    device::Device
    lane::Int
    chats::Vector{Union{Nothing,Row}}
end

(g::PinnedGPU)(store) = sample_gpu(store; device=g.device.index)

# The two Julia tasks run on the same thread and yield during Ollama I/O.
# Mark both calls even when one spans several shorter calls on the peer.
function begin_chat!(g::PinnedGPU,execution,sample,resident_bytes)
    device = only(sample["gpus"])
    device["index"] == g.device.index && (device["used_mib"]+1)*2^20 >= resident_bytes ||
        throw(ArgumentError("Assigned GPU does not have a resident model"))
    other = g.chats[3-g.lane]
    execution["mode"] = "pinned"
    execution["gpu_index"] = g.device.index
    execution["gpu_uuid"] = g.device.uuid
    execution["overlap"] = !isnothing(other)
    isnothing(other) || (other["overlap"] = true)
    g.chats[g.lane] = execution
end

end_chat!(g::PinnedGPU) = (g.chats[g.lane] = nothing)

function run_batch!(dir,data,transport,indices,stop)
    try
        for i in indices
            stop[] && return
            isfile(destination(dir,"STOP")) && (stop[]=true; return)
            isnothing(finished(dir,data,i)) || continue
            result = execute_call!(dir,data,transport,i)
            if transport isa Live && transport.gpu isa PinnedGPU && result["status"]=="failure"
                error("Pinned GPU call $i failed. Preserved the outcome and paused the run.")
            end
        end
    catch
        stop[] = true
        rethrow()
    finally
        try
            release!(transport)
        catch
            stop[] = true
            rethrow()
        end
    end
end

function execute_blocks!(dir,data,serial,workers,blocks)
    check_schedule(data,serial)
    stop = Ref(false)
    for block in blocks
        if isempty(block[2])
            run_batch!(dir,data,serial,block[1],stop)
        else
            @sync for lane in 1:2
                @async run_batch!(dir,data,workers[lane],block[lane],stop)
            end
        end
        stop[] && return
    end
    export_runs(dir,data)
end

# The parent owns the two loopback servers. The ordinary endpoints remain
# available for the exclusive blocks and are never terminated by this code.
function start_worker(repo,dir,gpu,children)
    work = mkpath(destination(dir,"gpu-$(gpu.lane)"))
    models = destination(repo,"data/local/gpu-check/models")
    isdir(models) || error("Missing local Ollama model store")
    listener = Sockets.listen(ip"127.0.0.1",0)
    port = last(Sockets.getsockname(listener))
    close(listener)
    host = "127.0.0.1:$port"
    cache = mkpath(destination(work,"cache"))
    tmp = mkpath(destination(work,"tmp"))
    # CUDA visibility alone leaves the other NVIDIA card available via Vulkan.
    cmd = addenv(`ollama serve`, "HOME"=>work, "TMPDIR"=>tmp, "XDG_CACHE_HOME"=>cache,
        "CUDA_CACHE_PATH"=>cache, "CUDA_VISIBLE_DEVICES"=>gpu.device.uuid,
        "OLLAMA_VULKAN"=>"false", "GGML_VK_VISIBLE_DEVICES"=>"-1",
        "OLLAMA_HOST"=>host, "OLLAMA_MODELS"=>models, "OLLAMA_TMPDIR"=>tmp,
        "OLLAMA_NO_CLOUD"=>"1", "OLLAMA_NOPRUNE"=>"1", "OLLAMA_NOHISTORY"=>"true",
        "OLLAMA_KV_CACHE_TYPE"=>"f16", "OLLAMA_MAX_LOADED_MODELS"=>"1",
        "OLLAMA_NUM_PARALLEL"=>"1")
    store = RunStore(repo,work,"http://$host")
    child = open(destination(work,"server.log"),"a") do log
        run(pipeline(cmd,stdout=log,stderr=log);wait=false)
    end
    push!(children,child)
    for _ in 1:120
        sleep(0.5)
        process_running(child) || error("Ollama could not start on $host")
        try
            api(store,"/api/version","version")
        catch err
            err isa Downloads.RequestError || rethrow()
            continue
        end
        worker = Live([store];gpu)
        process_running(child) || error("Ollama exited while starting on $host")
        return worker
    end
    error("Timed out starting Ollama on $host")
end

function stop_workers!(children)
    for child in children
        process_running(child) && kill(child)
    end
    for child in children
        wait(child)
    end
end

function require_idle(live)
    for store in live.servers
        isempty(live.request(store,"/api/ps","idle")["models"]) ||
            error("Another model is running on $(store.base_url)")
    end
end

function run_dual!(repo,dir,data,serial)
    check_schedule(data,serial)
    isfile(destination(dir,"STOP")) && return
    require_idle(serial)
    devices = available_devices()
    if length(devices)!=2 || !isdir(destination(repo,"data/local/gpu-check/models"))
        return execute!(dir,data,serial)
    end
    profiles = single_gpu_profiles(repo)
    potential = execution_blocks(data,profiles,devices,keys(serial.routes))
    any(block->!isempty(block[2]),potential) || return execute!(dir,data,serial)
    children = Union{Base.Process,Base.ProcessChain}[]
    try
        chats = Union{Nothing,Row}[nothing,nothing]
        workers = [start_worker(repo,dir,PinnedGPU(devices[k],k,chats),children)
                   for k in 1:2]
        all(w->w.version==serial.version,workers) || error("Mismatched worker runtime versions")
        foreach(require_idle,workers)
        common = intersect(keys(workers[1].routes),keys(workers[2].routes))
        blocks = execution_blocks(data,profiles,devices,common)
        execute_blocks!(dir,data,serial,workers,blocks)
    finally
        stop_workers!(children)
    end
end
