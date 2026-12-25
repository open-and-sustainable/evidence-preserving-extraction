module LocalModelDiagnostics
using Dates, Downloads, JSON3, SHA
export RunStore, api, save_json, sample_gpu, gpu_ids, digest, canonical, artifact_index, capture_logs
digest(path)=bytes2hex(open(sha256,path))
canonical(name)=occursin(':',last(split(name,'/'))) ? name : name*":latest"
struct RunStore
    root::String
    directory::String
    base_url::String
    timeout::Int
    downloader::Downloads.Downloader
end
function RunStore(root,directory,base_url;timeout=900)
    mkpath(directory)
    downloader=Downloads.Downloader()
    downloader.easy_hook=(easy,info)->Downloads.Curl.setopt(easy,Downloads.Curl.CURLOPT_LOW_SPEED_TIME,0)
    RunStore(root,directory,base_url,timeout,downloader)
end
function save_json(store,relative,value)
    path=joinpath(store.directory,relative*".json"); mkpath(dirname(path))
    open(io->JSON3.pretty(io,value),path,"w")
    path
end
function api(store,path,relative;payload=nothing)
    isnothing(payload) || save_json(store,relative*"-request",payload)
    output=IOBuffer()
    response=Downloads.request(store.base_url*path;method=isnothing(payload) ? "GET" : "POST",
        headers=["Content-Type"=>"application/json"],input=isnothing(payload) ? nothing : IOBuffer(JSON3.write(payload)),
        output,timeout=store.timeout,downloader=store.downloader,throw=false)
    raw=String(take!(output)); destination=joinpath(store.directory,relative*"-response.json"); mkpath(dirname(destination)); write(destination,raw)
    response isa Downloads.RequestError && throw(response)
    response.status==200 || error("HTTP $(response.status): $raw")
    value=JSON3.read(raw,Dict{String,Any})
    haskey(value,"error") && error(string(value["error"]))
    value
end
function sample_gpu(store; device=nothing)
    raw=read(`nvidia-smi --query-gpu=index,memory.used,memory.free,utilization.gpu --format=csv,noheader,nounits`,String)
    devices=isempty(strip(raw)) ? Any[] : [Dict("index"=>parse(Int,f[1]),"used_mib"=>parse(Int,f[2]),"free_mib"=>parse(Int,f[3]),"utilization_percent"=>parse(Int,f[4])) for f in (strip.(split(line,',')) for line in split(strip(raw),'\n'))]
    if !isnothing(device)
        filter!(d->d["index"]==device,devices)
        length(devices)==1 || error("Assigned GPU is unavailable")
    end
    sample=Dict("at_utc"=>string(now(UTC)),"gpus"=>devices)
    open(io->println(io,JSON3.write(sample)),joinpath(store.directory,"gpu-telemetry.jsonl"),"a")
    sample
end
gpu_ids(sample)=Set(gpu["index"] for gpu in sample["gpus"])
artifact_index(store)=[Dict("path"=>relpath(joinpath(dir,name),store.root),"bytes"=>filesize(joinpath(dir,name)),"sha256"=>digest(joinpath(dir,name))) for (dir,_,names) in walkdir(store.directory) for name in sort(names)]
function capture_logs(store,started)
    since=Dates.format(started,"yyyy-mm-dd HH:MM:SS")*" UTC"
    for (name,args) in (("ollama-runtime.log",["-u","ollama"]),("kernel-gpu.log",["-k"]))
        try write(joinpath(store.directory,name),read(Cmd(["journalctl","-b","--since="*since,"--no-pager",args...]),String))
        catch error; write(joinpath(store.directory,name),sprint(showerror,error)) end
    end
end
end
