module NoaaText
# Event type and narratives for selected NOAA rows, read from checksum-pinned
# raw annual detail files. Used only for linking and ranking, never extraction.
using DuckDB, SHA, Tables, TOML
export noaa_details

function noaa_details(root, manifest_path, years, state, event_ids)
    manifest = TOML.parsefile(manifest_path)
    files = [f for f in manifest["files"] if get(f, "table", "") == "details" && f["year"] in years]
    paths = map(files) do f
        path = joinpath(root, f["path"])
        bytes2hex(open(sha256, path)) == f["sha256"] || error("NOAA file changed: $(f["path"])")
        path
    end
    con = DuckDB.connect(DuckDB.DB())
    list = "[" * join(["'" * replace(p, "'" => "''") * "'" for p in paths], ",") * "]"
    result = DuckDB.execute(con, "SELECT EVENT_ID, EVENT_TYPE, EVENT_NARRATIVE, EPISODE_NARRATIVE FROM read_csv($list, all_varchar=true, union_by_name=true, strict_mode=false, ignore_errors=false) WHERE STATE='$state'")
    text(x) = ismissing(x) ? nothing : string(x)
    Dict(string(r.EVENT_ID) => (type=string(r.EVENT_TYPE), event=text(r.EVENT_NARRATIVE), episode=text(r.EPISODE_NARRATIVE))
         for r in Tables.rows(result) if string(r.EVENT_ID) in event_ids)
end
end
