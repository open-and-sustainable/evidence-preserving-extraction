module ExtractionContract
using JSON3, JSONSchema, SHA, TOML

export load_contract, render_prompt, render_messages, render_request, validate_output,
       contract_fingerprint, verify_frozen_contract

const REPO = normpath(joinpath(@__DIR__, ".."))
const COUNT_FIELDS = ("deaths", "injuries")
const MONEY_FIELDS = ("damage_direct", "loss_indirect")
const SMALL_NUMBERS = Dict(zip(
    split("zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety"),
    [0:20;30:10:90]))
const SCALES = Dict("hundred"=>100, "thousand"=>1000, "million"=>1000000, "billion"=>1000000000)

file_digest(path) = bytes2hex(open(sha256, path))

function load_contract(path=joinpath(REPO,"config","extraction-v1.toml"))
    config = TOML.parsefile(path)
    config["language"] == "en" || error("Current experiment is English only")
    schema_path = joinpath(REPO,config["schema_path"])
    examples_path = joinpath(REPO,config["examples_path"])
    schema_text = read(schema_path,String)
    schema_data = JSON3.read(schema_text,Dict{String,Any})
    schema_version = get(config,"schema_version",config["version"])
    schema_data["\$id"] == "urn:weather-extremes-corpus:" * schema_version || error("Schema/config version mismatch")
    Set(config["target_fields"]) == Set((COUNT_FIELDS..., MONEY_FIELDS...)) || error("Unexpected target fields")
    (; config, config_path=abspath(path), schema_path, schema_text,
       schema=JSONSchema.Schema(schema_data), examples_path,
       examples=JSON3.read(read(examples_path,String)))
end

function render_prompt(contract)
    io = IOBuffer()
    print(io,contract.config["system_prompt"],"\nJSON schema:\n",contract.schema_text)
    for id in contract.config["prompt_example_ids"]
        example = only(filter(c -> c["id"] == id,contract.examples))
        print(io,"\nExample Source text:\n",JSON3.write(example["text"]),
            "\nExample output:\n",JSON3.write(example["expected"]),"\n")
    end
    String(take!(io))
end

function render_messages(contract, text::AbstractString)
    input = contract.config["input"]
    [Dict("role"=>"system", "content"=>render_prompt(contract)),
     Dict("role"=>"user", "content"=>input["document_prefix"] * text * input["document_suffix"])]
end

function render_request(contract, text::AbstractString;
                        model=contract.config["model_comparison"]["first_model_alias"])
    policy = contract.config["request_policy"]
    policy["response_format"] == "json_schema" || error("The baseline requires schema-driven output")
    Dict("model"=>model, "messages"=>render_messages(contract,text),
         "temperature"=>contract.config["model_comparison"]["temperature"],
         "seed"=>policy["seed"], "reasoning_effort"=>policy["openai_reasoning_effort"],
         "max_tokens"=>policy["output_reserve_tokens"], "stream"=>policy["stream"],
         "response_format"=>Dict("type"=>policy["response_format"],
             "json_schema"=>Dict("name"=>replace(contract.config["version"],"-"=>"_"),
                 "strict"=>policy["schema_strict"],
                 "schema"=>JSON3.read(contract.schema_text,Dict{String,Any}))))
end

function contract_fingerprint(contract)
    Dict("config_version"=>contract.config["version"],"prompt_version"=>contract.config["prompt_version"],
        "schema_version"=>get(contract.config,"schema_version",contract.config["version"]),
        "language"=>contract.config["language"],"config_sha256"=>file_digest(contract.config_path),
        "schema_sha256"=>file_digest(contract.schema_path),"examples_sha256"=>file_digest(contract.examples_path),
        "rendered_prompt_sha256"=>bytes2hex(sha256(render_prompt(contract))),
        "validator_sha256"=>file_digest(@__FILE__),"project_sha256"=>file_digest(joinpath(REPO,"Project.toml")),
        "julia_manifest_sha256"=>file_digest(joinpath(REPO,"Manifest.toml")),"julia_version"=>string(VERSION))
end

function verify_frozen_contract(manifest_path)
    manifest = TOML.parsefile(joinpath(REPO,manifest_path))
    manifest["status"] == "frozen" || error("Protocol is not frozen")
    for file in manifest["files"]
        path = joinpath(REPO,file["path"])
        filesize(path) == file["bytes"] || error("Frozen file size changed: $path")
        file_digest(path) == file["sha256"] || error("Frozen file SHA-256 changed: $path")
    end
    contract = load_contract(joinpath(REPO,manifest["config_path"]))
    contract.config["status"] == "frozen_baseline" || error("Expected the frozen baseline configuration")
    contract_fingerprint(contract) == manifest["contract"] || error("Frozen implementation or environment changed")
    render_prompt(contract) == read(joinpath(REPO,manifest["protocol_path"]),String) || error("Frozen Extraction protocol changed")
    ids = String.(getindex.(contract.examples,"id"))
    length(ids) == length(unique(ids)) == manifest["synthetic_cases"] || error("Casebook changed")
    all(example["origin"] == "synthetic_contract_example" for example in contract.examples) || error("Expected synthetic cases only")
    prompt_ids = contract.config["prompt_example_ids"]
    all(id in ids for id in prompt_ids) || error("Unknown prompt example")
    length(prompt_ids) == manifest["cases_in_prompt"] || error("Prompt example count changed")
    length(ids) - length(prompt_ids) == manifest["cases_outside_prompt"] || error("Diagnostic case count changed")
    for example in contract.examples
        issues = validate_output(contract,example["expected"],String(example["text"]))
        isempty(issues) || error("Invalid frozen fixture $(example["id"]): $(join(issues,"; "))")
    end
    example = only(filter(example->example["id"] == manifest["preview_case_id"],contract.examples))
    preview = JSON3.read(read(joinpath(REPO,manifest["request_preview_path"]),String),Dict{String,Any})
    render_request(contract,String(example["text"])) == preview || error("Frozen request preview changed")
    contract
end

# This is a literal numeric check, not a semantic judgement about the number's
# role, qualification or attribution. Keep that distinction in every score report.
function literal_counts(evidence_text, field)
    zero_pattern = field == "injuries" ?
        r"\bno (?:reported )?injuries\b|\b(?:no one|nobody) (?:was |were )?(?:hurt|injured)\b"i :
        r"\bno (?:reported )?(?:deaths|fatalities)\b|\b(?:no one|nobody) (?:died|was killed)\b"i
    occursin(zero_pattern,evidence_text) && return Set([big(0)])
    numbers = Set{BigInt}()
    for m in eachmatch(r"(?<![\w.,])\d+(?:,\d{3})*(?!\w|[.,]\d)",evidence_text)
        push!(numbers,parse(BigInt,replace(m.match,","=>"")))
    end
    group, total = big(0), big(0)
    active, scaled = false, false
    for m in eachmatch(r"[a-z]+|[^\sa-z-]",lowercase(evidence_text))
        word = m.match
        if haskey(SMALL_NUMBERS,word)
            group += SMALL_NUMBERS[word]
            active = true
        elseif haskey(SCALES,word)
            base = active ? group : big(1)
            if word == "hundred"
                group = base*100
            else
                total += base*SCALES[word]
                group = big(0)
            end
            active, scaled = true, true
        elseif word == "and" && active && scaled
            continue
        else
            active && push!(numbers,total+group)
            group, total = big(0), big(0)
            active, scaled = false, false
        end
    end
    active && push!(numbers,total+group)
    numbers
end

function check_quote!(errors, evidence, text, path)
    if isnothing(evidence) || isempty(strip(evidence))
        push!(errors,"$path: missing supporting quote")
        return false
    end
    if !occursin(evidence,text)
        push!(errors,"$path: quote is not an exact substring of input text")
        return false
    end
    true
end

function check_text_claim!(errors, claim, text, path)
    value, evidence = claim["as_written"], claim["evidence"]
    if isnothing(value)
        isnothing(evidence) || push!(errors,"$path: missing text value must have null evidence")
    elseif isempty(strip(value))
        push!(errors,"$path: as_written text cannot be blank")
    elseif check_quote!(errors,evidence,text,path) && !occursin(value,evidence)
        push!(errors,"$path: as_written text does not occur in its supporting quote")
    end
end

function check_count!(errors, claim, text, field, path)
    evidence = claim["evidence"]
    if isnothing(evidence)
        all(isnothing(claim[k]) for k in ("value","upper_value","qualification","causal_scope")) ||
            push!(errors,"$path: count claim without evidence")
        return
    end
    check_quote!(errors,evidence,text,path)
    qualification, value, upper = claim["qualification"], claim["value"], claim["upper_value"]
    isnothing(qualification) && push!(errors,"$path: stated claim needs a qualification")
    isnothing(claim["causal_scope"]) && push!(errors,"$path: stated claim needs causal_scope, possibly unspecified")
    if qualification == "unquantified"
        all(isnothing,(value,upper)) || push!(errors,"$path: unquantified claim must have null numeric values")
        return
    end
    if isnothing(value)
        push!(errors,"$path: quantified claim needs a value")
        return
    end
    if qualification == "range"
        if isnothing(upper) || upper < value
            push!(errors,"$path: range needs an upper_value at least as large as value")
        end
    elseif !isnothing(upper)
        push!(errors,"$path: upper_value is only allowed for a range")
    end
    numbers = literal_counts(evidence,field)
    for (key, number) in (("value",value),("upper_value",upper))
        if !isnothing(number) && !(number in numbers)
            push!(errors,"$path/$key: numeric value is not supported by a recognised literal in its quote")
        end
    end
end

function check_money!(errors, claim, text, path)
    evidence = claim["evidence"]
    if isnothing(evidence)
        all(isnothing(v) for (k,v) in pairs(claim) if k != "evidence") ||
            push!(errors,"$path: money claim without evidence")
        return
    end
    check_quote!(errors,evidence,text,path)
    qualification, amount = claim["qualification"],claim["amount_as_written"]
    isnothing(qualification) && push!(errors,"$path: stated claim needs a qualification")
    if qualification == "unquantified"
        isnothing(amount) || push!(errors,"$path: unquantified money claim must have null amount_as_written")
    elseif isnothing(amount)
        push!(errors,"$path: quantified or explicit-zero claim needs amount_as_written")
    end
    for key in ("amount_as_written","currency_as_written","scope_as_written")
        value = claim[key]
        if !isnothing(value)
            if isempty(strip(value))
                push!(errors,"$path/$key: as_written span cannot be blank")
            elseif !occursin(value,evidence)
                push!(errors,"$path/$key: as_written span is absent from its supporting quote")
            end
        end
    end
end

function validate_output(contract, output, text::AbstractString)
    issue = JSONSchema.validate(contract.schema,output)
    isnothing(issue) || return ["schema: " * sprint(show,issue)]
    errors = String[]
    for (i,record) in enumerate(output["records"])
        prefix = "#/records/$(i-1)"
        for field in ("place","date")
            check_text_claim!(errors,record[field],text,"$prefix/$field")
        end
        for field in COUNT_FIELDS
            check_count!(errors,record[field],text,field,"$prefix/$field")
        end
        for field in MONEY_FIELDS
            check_money!(errors,record[field],text,"$prefix/$field")
        end
        for (j,ambiguity) in enumerate(record["ambiguities"])
            check_quote!(errors,ambiguity["evidence"],text,"$prefix/ambiguities/$(j-1)")
        end
        if all(isnothing(record[field]["evidence"]) for field in (COUNT_FIELDS..., MONEY_FIELDS...)) && isempty(record["ambiguities"])
            push!(errors,"$prefix: a record needs a target claim or a relevant ambiguity")
        end
    end
    errors
end
end
