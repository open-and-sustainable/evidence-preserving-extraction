module SourceRetrieval

using Downloads, SHA, TOML
export source_collections, destination, inspect_file, retrieve_file

digest(path) = bytes2hex(open(sha256, path))

function destination(root, relative)
    isabspath(relative) && error("Expected a relative data path: $relative")
    base = rstrip(abspath(root), '/')
    isempty(base) && (base = "/")
    path = abspath(joinpath(base, relative))
    prefix = base == "/" ? base : base * "/"
    path != base && startswith(path, prefix) || error("Data path escapes the data root: $relative")
    current = path
    while current != base
        islink(current) && error("Source paths must not contain symlinks: $relative")
        current = dirname(current)
    end
    path
end

function source_collections(repo, selection; registry="data/sources.toml")
    settings = TOML.parsefile(joinpath(repo, registry))
    entries = filter(entry -> get(entry, "enabled", true), settings["collections"])
    ids = [entry["id"] for entry in entries]
    length(ids) == length(unique(ids)) || error("Duplicate collection IDs")
    selection == "all" || selection in ids || error("Unknown collection: $selection")
    result = Dict{String,Any}[]
    for entry in entries
        selection in ("all", entry["id"]) || continue
        manifest_path = destination(repo, entry["manifest"])
        digest(manifest_path) == entry["manifest_sha256"] || error("Source manifest changed: $(entry["id"])")
        manifest = TOML.parsefile(manifest_path)
        files = manifest["files"]
        length(files) == entry["files"] || error("File count differs from registry")
        sum(file["bytes"] for file in files) == entry["bytes"] || error("Byte count differs from registry")
        paths = [file["path"] for file in files]
        length(paths) == length(unique(paths)) || error("Duplicate source paths")
        for file in files
            file["bytes"] >= 0 || error("Negative source byte count")
            occursin(r"^[a-f0-9]{64}$", file["sha256"]) || error("Invalid source SHA-256")
            startswith(file["url"], "https://") || error("Expected an HTTPS source URL")
        end
        push!(result, Dict("id" => entry["id"], "manifest" => entry["manifest"],
            "manifest_sha256" => entry["manifest_sha256"], "files" => files))
    end
    result
end

function inspect_file(root, file; verify_sha256=true)
    path = destination(root, file["path"])
    status = if !ispath(path)
        "missing"
    elseif !isfile(path)
        "not_a_file"
    elseif filesize(path) != file["bytes"]
        "size_mismatch"
    elseif !verify_sha256
        "size_matches_hash_unchecked"
    elseif digest(path) != file["sha256"]
        "sha256_mismatch"
    else
        "verified"
    end
    Dict("path" => file["path"], "expected_bytes" => file["bytes"],
        "expected_sha256" => file["sha256"], "status" => status)
end

function retrieve_file(root, file; download=(url, path) -> Downloads.download(url, path; timeout=1800))
    finding = inspect_file(root, file)
    finding["status"] == "verified" && return finding
    finding["status"] == "missing" || error("Existing source file differs; preserved without overwrite: $(file["path"])")
    path = destination(root, file["path"])
    mkpath(dirname(path))
    temporary, io = mktemp(dirname(path))
    close(io)
    try
        download(file["url"], temporary)
        filesize(temporary) == file["bytes"] || error("Downloaded size differs: $(file["path"])")
        digest(temporary) == file["sha256"] || error("Downloaded SHA-256 differs: $(file["path"])")
        # Never replace a source file, including one created during the download.
        destination(root, file["path"]) == path || error("Destination changed")
        mv(temporary, path; force=false)
    finally
        ispath(temporary) && rm(temporary)
    end
    finding["status"] = "downloaded_and_verified"
    finding
end

end
