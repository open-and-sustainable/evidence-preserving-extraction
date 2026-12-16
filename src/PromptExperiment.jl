module PromptExperiment
using SHA, TOML
export load_units_protocol, replace_protocol, verify_prompt_change
digest(path)=bytes2hex(open(sha256,path))
function load_units_protocol(repo,manifest_path,configuration,base_protocol)
    manifest=TOML.parsefile(joinpath(repo,manifest_path))
    plan=TOML.parsefile(joinpath(repo,configuration))
    digest(joinpath(repo,plan["baseline_manifest"]))==manifest["baseline_manifest_sha256"] || error("Prepared variant's baseline lock changed")
    digest(joinpath(repo,configuration))==manifest["config_sha256"] || error("Prepared prompt configuration changed")
    for file in manifest["artifacts"]
        path=joinpath(repo,file["path"])
        filesize(path)==file["bytes"] && digest(path)==file["sha256"] || error("Prepared prompt artifact changed")
    end
    bytes2hex(sha256(base_protocol))==manifest["base_prompt_sha256"] || error("Base protocol changed")
    plan["placement"]=="after_base_protocol" || error("Unregistered instruction placement")
    protocol=base_protocol*"\n"*plan["instruction"]
    bytes2hex(sha256(protocol))==manifest["variant_prompt_sha256"] || error("Rendered variant differs from the reviewed preparation")
    protocol
end
function verify_prompt_change(before,after,base_protocol,variant_protocol)
    length(before["messages"])==length(after["messages"])==2 || error("A request must have only the protocol and source messages")
    before["messages"][1]["content"]==base_protocol || error("Baseline Extraction protocol differs")
    after["messages"][1]["content"]==variant_protocol || error("Variant Extraction protocol differs")
    restored=deepcopy(after)
    restored["messages"][1]["content"]=before["messages"][1]["content"]
    restored==before || error("A field other than the Extraction protocol changed")
    true
end
function replace_protocol(request,base_protocol,variant_protocol)
    revised=deepcopy(request)
    revised["messages"][1]["content"]=variant_protocol
    verify_prompt_change(request,revised,base_protocol,variant_protocol)
    revised
end
end
