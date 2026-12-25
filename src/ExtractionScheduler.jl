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

# A zero capacity means the ordinary endpoints need exclusive access.
struct CallBatch
    capacity::Int
    indices::Vector{Int}
end

# Preserve the barriers in the frozen schedule. Only independent calls
# between consecutive barriers may move between the two workers.
function execution_blocks(data,profiles,devices,local_digests)
    length(devices)==2 && devices[1].free_mib>=devices[2].free_mib &&
        devices[1].uuid != devices[2].uuid && devices[1].index != devices[2].index ||
        error("Expected two GPUs ordered by decreasing available memory")
    blocks = Vector{CallBatch}[]
    for (i,t) in enumerate(data.tasks)
        eligible = eligible_devices(data,t,profiles,devices,local_digests)
        if isempty(blocks) || (first(last(blocks)).capacity==0) != (eligible==0)
            push!(blocks,CallBatch[])
        end
        block = last(blocks)
        if isempty(block) || (eligible>0 && t["condition"] != data.tasks[i-1]["condition"])
            push!(block,CallBatch(eligible,Int[]))
        end
        push!(last(block).indices,i)
    end
    blocks
end

function pending_batches(dir,data,block)
    queue = CallBatch[]
    for batch in block
        pending = [i for i in batch.indices if isnothing(finished(dir,data,i))]
        isempty(pending) || push!(queue,CallBatch(batch.capacity,reverse!(pending)))
    end
    queue
end

# The two @async workers share one Julia thread. Select and pop a single
# call without any yielding I/O, so the peer can never claim the same ID.
function take_call!(queue,active,lane)
    fits(k) = k>0 && lane<=queue[k].capacity && !isempty(queue[k].indices)
    k = active[lane]
    if !fits(k)
        peer = active[3-lane]
        # Prefer an unoccupied model. If only the peer's batch fits, help
        # finish it on this card, retaining separate chats and telemetry.
        k = something(findfirst(j->j!=peer && fits(j),eachindex(queue)),peer)
        fits(k) || return nothing
        active[lane] = k
    end
    pop!(queue[k].indices)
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
    cursor = 0
    function next_call()
        cursor += 1
        cursor>length(indices) ? nothing : indices[cursor]
    end
    run_worker!(dir,data,transport,next_call,stop)
end

function run_worker!(dir,data,transport,next_call,stop)
    try
        while !stop[]
            isfile(destination(dir,"STOP")) && (stop[]=true; return)
            i = next_call()
            isnothing(i) && return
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
        if first(block).capacity==0
            run_batch!(dir,data,serial,only(block).indices,stop)
        else
            queue = pending_batches(dir,data,block)
            active = [0,0]
            @sync for lane in 1:2
                @async run_worker!(dir,data,workers[lane],()->take_call!(queue,active,lane),stop)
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
    any(block->any(b->b.capacity==2,block),potential) || return execute!(dir,data,serial)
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
