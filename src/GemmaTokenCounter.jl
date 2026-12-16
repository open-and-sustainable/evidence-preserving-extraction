"""
Gemma token counter in Julia, without a tokenizer library: the BPE of the pinned Gemma
tokenizer.json (added tokens, spaces replaced by U+2581, no split, merges by rank with the
leftmost pair first, byte fallback for characters outside the vocabulary) and the chat framing
of a system plus user request with thinking disabled. It counts tokens only. Its agreement
with Ollama's native prompt-token counts is checked by scripts/check_gemma_token_counter.jl
before any use.
"""
module GemmaTokenCounter
using JSON3, SHA, TOML
export load_gemma_counter, count_gemma_text, render_gemma_request_text, count_gemma_request

struct Counter
    added::Vector{String}                              # added tokens, longest first
    vocab::Dict{String,Int}
    merges::Dict{Tuple{Int,Int},Tuple{Int,Int}}        # (left, right) => (rank, merged id)
    bytes::Vector{Int}                                 # byte value + 1 => id of <0xXX>
    cache::Dict{String,Int}
end

"""A binary min-heap of (rank, position, merged id), so no package beyond the frozen environment is needed."""
function heap_push!(h::Vector{NTuple{3,Int}}, x)
    push!(h, x); i = length(h)
    while i > 1 && h[i] < h[i ÷ 2]
        h[i], h[i ÷ 2] = h[i ÷ 2], h[i]; i ÷= 2
    end
end
function heap_pop!(h::Vector{NTuple{3,Int}})
    top = h[1]; h[1] = h[end]; pop!(h); i = 1; n = length(h)
    while true
        l = 2i; r = l + 1; s = i
        l <= n && h[l] < h[s] && (s = l)
        r <= n && h[r] < h[s] && (s = r)
        s == i && break
        h[i], h[s] = h[s], h[i]; i = s
    end
    top
end

function load_gemma_counter(root, manifest_path)
    source = TOML.parsefile(manifest_path)
    file = only(filter(f -> f["name"] == "tokenizer.json", source["files"]))
    path = joinpath(root, file["path"])
    filesize(path) == file["bytes"] && bytes2hex(open(sha256, path)) == file["sha256"] || error("Pinned Gemma tokenizer changed")
    spec = JSON3.read(read(path, String))
    spec.normalizer.type == "Replace" && spec.normalizer.pattern.String == " " && spec.normalizer.content == "▁" || error("Unexpected normalizer")
    spec.pre_tokenizer.type == "Split" && spec.pre_tokenizer.pattern.String == " " || error("Unexpected pre-tokenizer")
    model = spec.model
    model.type == "BPE" && isnothing(model.dropout) && model.byte_fallback && !model.ignore_merges &&
        isnothing(model.continuing_subword_prefix) && isnothing(model.end_of_word_suffix) || error("Unexpected BPE settings")
    all(a -> !a.normalized && !a.lstrip && !a.rstrip && !a.single_word, spec.added_tokens) || error("Unexpected added-token options")
    vocab = Dict{String,Int}(String(k) => v for (k, v) in model.vocab)
    merges = Dict{Tuple{Int,Int},Tuple{Int,Int}}()
    for (rank, merge) in enumerate(model.merges)
        pair = merge isa AbstractString ? split(merge, ' ') : collect(merge)
        length(pair) == 2 || error("Unexpected merge: $merge")
        a, b = String(pair[1]), String(pair[2])
        merges[(vocab[a], vocab[b])] = (rank, vocab[a * b])
    end
    bytes = [vocab["<0x" * uppercase(string(b, base=16, pad=2)) * ">"] for b in 0:255]
    added = sort([String(a.content) for a in spec.added_tokens]; by=ncodeunits, rev=true)
    Counter(added, vocab, merges, bytes, Dict{String,Int}())
end

"""Tokens of one normalised word: characters (or their UTF-8 bytes when outside the vocabulary),
then merges applied lowest rank first, leftmost first among equal ranks."""
function bpe_count(c::Counter, word::String)
    get!(c.cache, word) do
        ids = Int[]
        for ch in word
            id = get(c.vocab, string(ch), -1)
            if id >= 0
                push!(ids, id)
            else
                append!(ids, c.bytes[b + 1] for b in codeunits(string(ch)))
            end
        end
        n = length(ids); n <= 1 && return n
        next = collect(2:n+1); prev = collect(0:n-1); alive = trues(n)
        next[n] = 0
        heap = NTuple{3,Int}[]                                 # (rank, position, merged id)
        for i in 1:n-1
            m = get(c.merges, (ids[i], ids[i+1]), nothing)
            isnothing(m) || heap_push!(heap, (m[1], i, m[2]))
        end
        count = n
        while !isempty(heap)
            rank, i, merged = heap_pop!(heap)
            alive[i] && next[i] != 0 || continue
            j = next[i]
            m = get(c.merges, (ids[i], ids[j]), nothing)
            !isnothing(m) && m[2] == merged || continue
            ids[i] = merged; alive[j] = false; next[i] = next[j]
            next[j] != 0 && (prev[next[j]] = i)
            count -= 1
            if prev[i] != 0
                p = get(c.merges, (ids[prev[i]], ids[i]), nothing)
                isnothing(p) || heap_push!(heap, (p[1], prev[i], p[2]))
            end
            if next[i] != 0
                q = get(c.merges, (ids[i], ids[next[i]]), nothing)
                isnothing(q) || heap_push!(heap, (q[1], i, q[2]))
            end
        end
        count
    end
end

count_segment(c::Counter, segment::AbstractString) = isempty(segment) ? 0 : bpe_count(c, replace(String(segment), ' ' => '▁'))

"""Tokens of a rendered text: added tokens are single tokens; the text between them is normalised and merged."""
function count_gemma_text(c::Counter, text::AbstractString)
    n = 0; i = 1; start = 1; stop = ncodeunits(text)
    while i <= stop
        token = nothing
        for a in (codeunit(text, i) == UInt8('<') ? c.added : ())
            if i + ncodeunits(a) - 1 <= stop && startswith(SubString(text, i), a)
                token = a; break
            end
        end
        if isnothing(token)
            i = nextind(text, i)
        else
            n += count_segment(c, SubString(text, start, prevind(text, i))) + 1
            i += ncodeunits(token); start = i
        end
    end
    n + count_segment(c, SubString(text, start))
end

"""Jinja's trim filter (Python str.strip): Unicode whitespace plus the separators U+001C to U+001F."""
template_trim(s) = strip(c -> isspace(c) || '\x1c' <= c <= '\x1f', s)

"""The Gemma chat-template rendering of a system message and a user message (both trimmed, as the
template does), generation prompt added, thinking disabled, no tools."""
function render_gemma_request_text(messages)
    [m["role"] for m in messages] == ["system", "user"] || error("Expected one system and one user message")
    system = template_trim(messages[1]["content"]); user = template_trim(messages[2]["content"])
    "<bos><|turn>system\n" * system * "<turn|>\n<|turn>user\n" * user * "<turn|>\n<|turn>model\n<|channel>thought\n<channel|>"
end

count_gemma_request(c::Counter, messages) = count_gemma_text(c, render_gemma_request_text(messages))
end
