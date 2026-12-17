module CorpusArchives

export foreach_json_member

function field(bytes)
    stop = findfirst(iszero, bytes)
    String(isnothing(stop) ? bytes : bytes[1:stop-1])
end

"""Read JSON members from a gzip tar stream without extracting files to disk."""
function foreach_json_member(callback, path)
    open(`gzip --decompress --stdout -- $path`) do io
        extended_name = ""
        while !eof(io)
            header = read(io, 512)
            length(header) == 512 || error("Truncated tar header: $path")
            all(iszero, header) && continue
            name = field(header[1:100])
            prefix = field(header[346:500])
            startswith(field(header[258:263]), "ustar") && !isempty(prefix) && (name = prefix * "/" * name)
            size = parse(Int, strip(field(header[125:136])); base=8)
            payload = read(io, size)
            length(payload) == size || error("Truncated tar member: $name")
            padding = mod(-size, 512)
            length(read(io, padding)) == padding || error("Truncated tar padding: $name")
            kind = Char(header[157])
            if kind == 'x'
                found = match(r"(?m)^\d+ path=(.*)$", String(payload))
                isnothing(found) || (extended_name = found[1])
            elseif kind == 'L'
                extended_name = rstrip(field(payload), '\n')
            elseif kind in ('0', '\0')
                isempty(extended_name) || (name = extended_name)
                extended_name = ""
                endswith(name, ".json") && callback(name, payload)
            elseif kind in ('1', '2') && endswith(name, ".json")
                error("Linked JSON member requires explicit handling: $name")
            end
        end
    end
end

end
