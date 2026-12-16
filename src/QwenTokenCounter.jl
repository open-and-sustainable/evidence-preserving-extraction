"""
Qwen token counter in Julia, without a tokenizer library: the byte-level BPE of the pinned
Qwen tokenizer.json (added tokens, NFC, the Split regex, byte-to-unicode mapping, merges by
rank) and the chat framing of a system plus user request with thinking disabled. It counts
tokens only. Its agreement with Ollama's native prompt-token counts is checked by
scripts/check_qwen_token_counter.jl before any use.
"""
module QwenTokenCounter
using JSON3, SHA, TOML, Unicode
export load_qwen_counter, count_text, render_request_text, count_request

struct Counter
    added::Vector{String}                 # added tokens, longest first
    pattern::Regex
    ranks::Dict{Tuple{String,String},Int}
    bytes::Vector{Char}                   # byte value + 1 => byte-level character
    cache::Dict{String,Int}
end

"""GPT-2 byte-to-unicode table."""
function byte_characters()
    printable = [33:126; 161:172; 174:255]
    codes = Dict(b => b for b in printable); n = 0
    for b in 0:255
        haskey(codes, b) && continue
        codes[b] = 256 + n; n += 1
    end
    [Char(codes[b]) for b in 0:255]
end

function load_qwen_counter(root, manifest_path)
    source = TOML.parsefile(manifest_path)
    file = only(filter(f -> f["name"] == "tokenizer.json", source["files"]))
    path = joinpath(root, file["path"])
    filesize(path) == file["bytes"] && bytes2hex(open(sha256, path)) == file["sha256"] || error("Pinned Qwen tokenizer changed")
    spec = JSON3.read(read(path, String))
    spec.normalizer.type == "NFC" || error("Unexpected normalizer")
    steps = spec.pre_tokenizer.pretokenizers
    length(steps) == 2 && steps[1].type == "Split" && steps[1].behavior == "Isolated" && !steps[1].invert &&
        steps[2].type == "ByteLevel" && !steps[2].add_prefix_space && !steps[2].use_regex || error("Unexpected pre-tokenizer")
    model = spec.model
    model.type == "BPE" && isnothing(model.dropout) && !model.byte_fallback && !model.ignore_merges &&
        isempty(something(model.continuing_subword_prefix, "")) && isempty(something(model.end_of_word_suffix, "")) || error("Unexpected BPE settings")
    all(a -> !a.normalized && !a.lstrip && !a.rstrip && !a.single_word, spec.added_tokens) || error("Unexpected added-token options")
    ranks = Dict{Tuple{String,String},Int}()
    for (rank, merge) in enumerate(model.merges)
        pair = merge isa AbstractString ? split(merge, ' ') : collect(merge)
        length(pair) == 2 || error("Unexpected merge: $merge")
        ranks[(String(pair[1]), String(pair[2]))] = rank
    end
    added = sort([String(a.content) for a in spec.added_tokens]; by=length, rev=true)
    Counter(added, Regex(String(steps[1].pattern.Regex)), ranks, byte_characters(), Dict{String,Int}())
end

"""Tokens of one pre-token after byte-level mapping, by applying merges lowest rank first."""
function bpe_count(c::Counter, piece::String)
    get!(c.cache, piece) do
        word = [string(ch) for ch in piece]
        while length(word) > 1
            best = typemax(Int); at = 0
            for i in 1:length(word)-1
                r = get(c.ranks, (word[i], word[i+1]), typemax(Int))
                r < best && (best = r; at = i)
            end
            at == 0 && break
            a, b = word[at], word[at+1]; merged = String[]; i = 1
            while i <= length(word)
                if i < length(word) && word[i] == a && word[i+1] == b
                    push!(merged, a * b); i += 2
                else
                    push!(merged, word[i]); i += 1
                end
            end
            word = merged
        end
        length(word)
    end
end

function count_segment(c::Counter, segment::AbstractString)
    isempty(segment) && return 0
    text = Unicode.normalize(String(segment), :NFC)
    n = 0; consumed = 0                   # last byte index consumed
    for m in eachmatch(c.pattern, text)
        m.offset > consumed + 1 && (n += count_piece(c, text[consumed+1:prevind(text, m.offset)]))
        isempty(m.match) && continue
        n += count_piece(c, String(m.match)); consumed = m.offset + ncodeunits(m.match) - 1
    end
    consumed < ncodeunits(text) && (n += count_piece(c, text[nextind(text, consumed):end]))
    n
end
count_piece(c::Counter, piece::AbstractString) = bpe_count(c, String([c.bytes[b + 1] for b in codeunits(piece)]))

"""Tokens of a rendered text: added tokens are single tokens; the text between them is normalised, split and merged."""
function count_text(c::Counter, text::AbstractString)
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

"""The Qwen chat-template rendering of a system message and a user message (both trimmed, as the template
does), generation prompt added, thinking disabled, no tools."""
function render_request_text(messages)
    [m["role"] for m in messages] == ["system", "user"] || error("Expected one system and one user message")
    system = template_trim(messages[1]["content"]); user = template_trim(messages[2]["content"])
    isempty(system) && error("Empty system message")
    "<|im_start|>system\n" * system * "<|im_end|>\n<|im_start|>user\n" * user *
        "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
end

count_request(c::Counter, messages) = count_text(c, render_request_text(messages))
end
