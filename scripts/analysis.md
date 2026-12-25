# Evaluating saved extractions

Run from the repository root with the [Julia environments](../README.md#julia-tools)
prepared. The command reads one JSON object per line and creates a new directory
under `results/`. It calls no model. Both input and output paths are relative
to the repository. Omit the plan for individual summaries and adjacent levels.

```bash
julia --project=. scripts/analyze_results.jl runs/articles.jsonl analysis runs/plan.json > data/local/analysis.log 2>&1
```

`checks.jsonl` holds per-run status, evidence positions, scores, costs and
optional benchmark candidates. `summary.json` holds the effective plan, group
summaries and paired estimates. Existing results are never replaced.

## Pilot preparation and execution

The three commands below are independent. Choose a run name and seed before
sampling. The example seed is illustrative. Use the cleaned news collections
and supply a local text file containing the known prior article IDs, one per
line. Use an empty file only if there are no known IDs. An ID is the hex SHA-256
of collection, state, city, outlet, publication date, URL, title and body joined
by single NUL bytes in that order, using the cleaned strings.

```bash
julia --project=. scripts/pilot.jl prepare pilot 12345 data/local/prior-ids.txt > data/local/prepare.log 2>&1
julia --project=. scripts/pilot.jl run pilot > data/local/pilot.log 2>&1
julia --project=. scripts/analyze_results.jl runs/pilot/articles.jsonl pilot runs/pilot/analysis.json --noaa > data/local/analysis.log 2>&1
```

Preparation checks the state-year counts, excludes prior IDs and samples
4,096 articles. Each populated state-year receives one place, then a share
of the remainder proportional to its size, with cumulative rounding. The
allocation reserves one article for later work in strata with at least two
records. Within strata, systematic sampling follows collection and body
word-count quartile, with randomized ties. A random draw per ordered block
of 16 and then four yields nested samples of 256 and 64. The title and body
form the article supplied to each model.

Review the saved `prompts.json`, `tasks.jsonl`, `settings.json` and
`analysis.json` in the run directory before extraction. Preparation freezes
these files and the sample by digest. The [pilot inventory](../config/pilot.csv)
defines 18 family representatives, 21 checkpoints and 104 distinct settings.
The first two representatives screen the full sample at L0. All representatives
run L0, L5 and L8 on 256 articles and the remaining levels on 64. The precision
panel runs those three anchor levels on 64 articles. Shared calls run once,
in the precision block. A seeded order and balanced cyclic rotations vary the
position of each setting within checkpoint and level. Total volume is 44,928
separate chats. No earlier decision gates a later task.

Execution requires Linux, `nvidia-smi` and local Ollama servers with the
pinned models already present. The runner looks on loopback ports 11876 and
11434, in that order. To serve the project model cache in a separate terminal
from the repository root, use the following environment.

```bash
HOME="$PWD/data/local/gpu-check/home" OLLAMA_MODELS="$PWD/data/local/gpu-check/models" \
OLLAMA_HOST=127.0.0.1:11876 OLLAMA_KV_CACHE_TYPE=f16 OLLAMA_NUM_PARALLEL=1 \
OLLAMA_MAX_LOADED_MODELS=1 OLLAMA_NO_CLOUD=1 OLLAMA_NOPRUNE=1 \
ollama serve > data/local/ollama.log 2>&1
```

Keep both endpoints idle before starting the run and use the same runtime
and FP16 cache on both. The runner checks the served digest, window, format
and GPU residency. Each request uses temperature zero, batch size 128,
an 8,192-token output allowance and a fresh message list. It disables
truncation and context shifting. If the reported prompt token count leaves
insufficient room, the output is marked as overflow and excluded. The
runtime's default reasoning mode is retained. Generated tokens include
reasoning. A separate reasoning count is recorded only if provided.

### Scheduling on two GPUs

The pilot and main study share `run_extraction`. The command above takes
any frozen run name. By default it starts two temporary local Ollama servers
using the project model cache, each restricted to a different NVIDIA GPU
by UUID. They use separate loopback ports, logs and temporary directories.
Use `run NAME --serial` for the original one-model execution on the ordinary
endpoints. Both modes use the same lock, task numbers and saved results.
The runner falls back to serial execution if there are fewer or more than
two GPUs, the project cache is absent, or no independent batches can pair.

An independent task has position zero. The scheduler checks the exact
model name, digest and window against [single-card measurements](../config/single_gpu.csv).
The entries give observed GPU memory use in MiB after a one-token generation
at 16K on the 24 GB card. Assignment requires at least another 2,048 MiB
free and the same model in both worker inventories. The measurements inform
placement. The runner still verifies full residency for each call.

Workers draw unfinished calls from a shared queue. Each keeps its current
model loaded while it has work. A free worker takes the next eligible batch
that its peer is not processing. If only the peer's model fits, the free
worker loads a separate copy and takes different articles from that batch.
Each task number is assigned once. Both workers finish and unload before
any ordered task, task marked
`exclusive: true`, or configuration without a suitable measurement.
These tasks use the ordinary endpoints with both GPUs available. In
particular the pilot's precision and context comparisons run serially.
On resume, completed calls may be scattered across the schedule. The
export restores the original order. A pinned worker failure pauses the run
after saving the failure and allowing its peer to finish the current call.

For pinned calls, telemetry covers only the assigned GPU. The execution
record identifies the card and gives UTC start and end times and whether
another chat overlapped. Condition summaries separate elapsed time by
execution mode, GPU index and overlap. Earlier calls without metadata
remain distinguishable. Summed inference time measures work across calls.
Overlapping intervals count only once toward wall time. Hardware and shared
host load can affect comparisons between models.

Each completed call has a numbered directory under `calls/` with request,
response, telemetry and result files. Treat all run files as local source
data. Create an empty `STOP` file in the run directory to stop between calls.
Remove it before repeating the run command to resume. The runner skips all
recorded outcomes, including failures, and makes no automatic retries.
After the final call it assembles `articles.jsonl` for analysis.

## Model response and analysis record

The [level-specific prompts](../src/PilotPrompts.jl) use response format
version 2. Each call saves the original response separately. The runner
converts it to the analysis format below without filling gaps from the
article or from other mentions. A schedule prepared with a different
prompt version requires its corresponding runner.

At L0 and L1 the model returns a detection decision in `status`. Starting
at L1 each mention specifies a single `kind`, a `value` and its `evidence`.
At L2–L8 the model returns `mentions` and `claims`. A nonempty claim list
indicates reported damage, an empty list indicates no reported damage,
and a null list records abstention.

Every claim must include all fields requested at its level. Each field
contains a verbatim value and supporting passage together. The model must
use null for unknown details. The damage field always requires a value.
For example, an L2 response with an unassessed amount could be

```json
{
  "mentions": [{"kind":"hazard","value":"Wind","evidence":"Wind broke the gate."}],
  "claims": [{
    "damage":{"value":"broke the gate","evidence":"Wind broke the gate."},
    "amount":null
  }]
}
```

The runner separates the value and quotation into the corresponding
analysis fields and omits unknown details. Jacquard checks the original
strings. A valid response structure alone establishes neither textual
support nor completeness.

## Article and schedule

This synthetic example is one input line.

```json
{"article_id":"a1","content":"Hail broke two windows.","inclusion_probability":0.1,"detection_reference":true,"runs":[{"condition":"A","level":0,"status":"claim","seconds":1},{"condition":"B","level":0,"status":"empty","seconds":2}]}
```

Each `article_id` and `variant` pair is unique. The default variant is
`original`. Reuse the ID for controlled variants with different text. Give
each scheduled condition and level one row, including failures. Use a distinct
condition for each model, context, method, order or repeat. Supply the joint
inclusion probability for that run when it belongs to a nested subset.
An absent row means outside the scheduled subset. Mark a missing scheduled
result explicitly as `missing`.

| Level | Additional content in each decided answer |
| --- | --- |
| L0 | `status` is `claim` for reported direct damage that occurred or `empty` for an explicit negative |
| L1 | `mentions` lists unlinked single-field objects with `amount`, `place`, `time` or `hazard` |
| L2 | `claims` lists objects with required `damage` and optional `amount` |
| L3–L5 | Add `place`, `time` and `cause` in that order |
| L6–L8 | Add `event`, `speaker` and `certainty` in that order |

Include all earlier arrays at each level. Use empty arrays when applicable.
At L2 and above, `claim` requires at least one damage item. Omit unknown
fields. A zero amount is an observed value. Use separate records for conflicting
accounts. Each value is a string as written in the source. An item's optional
`evidence` maps each field to a verbatim passage. For example, an L5 run
inside `runs` can take this form.

```json
{
  "condition": "A", "level": 5, "status": "claim",
  "mentions": [{"amount":"two"}, {"hazard":"Hail"}],
  "claims": [{
    "damage":"windows", "amount":"two", "cause":"Hail",
    "evidence":{"damage":"Hail broke two windows.","amount":"two windows","cause":"Hail broke two windows."}
  }]
}
```

Use `abstention`, `overflow`, `failure` or `invalid` for other outcomes.
Supply `reason` for failure categories. Record `complete_article` explicitly
for coverage. A decision on a truncated article is invalid. Missing telemetry
stays unknown. `seconds` excludes `load_seconds`. Other measurements include
`input_tokens`, `output_tokens`, `reasoning_tokens`, `sample_interval_ms`,
`idle_bytes` and `gpu_samples`. Each GPU snapshot is either a transport
telemetry object or a vector of used bytes in fixed device order. Peak combined
memory is the maximum synchronized sum across devices.

## What the scores establish

- Jacquard checks the quotation in the article and the written value within
  it. Missing passages, missing values and absent quotations remain distinct.
  These checks alone cannot establish attribution or its certainty.
- Supply `detection_reference` only when an independent Boolean answer exists.
  For complete independent labels, `references` maps keys such as `L5` to the
  same answer structure as a run, without condition or level. Each label must
  exhaustively cover that level. Its detection decision applies across levels
  of that article variant. Omit unknown references. Unsupported causal links
  cannot be scored from text overlap alone.
- Values match after whitespace normalization. Comparisons preserve case,
  record multiplicity and associations. Each reference can match once.
  A wrong link counts a matching value lost when the damage anchor is required.
  The attribution check keeps damage, cause, speaker and certainty together.
  An exact record includes all reported fields for that level. Identical
  damage strings cannot distinguish otherwise unidentified items.
- Accuracy, precision, recall, F1 and false-positive rates use decided,
  referenced cases. False-positive rates use known negatives. Flag rates
  describe decisions among responses. Report response coverage alongside
  these rates. Undefined ratios are null. Optional numeric `detection_score`
  in [0, 1] enables a weighted ROC curve and precision at each threshold
  when both reference classes occur. Ties enter together.
- Estimates weight each article by its inverse inclusion probability.
  Status, evidence, benchmark and paired error counts are raw. Confusion
  totals are weighted. Seconds per correct record divide weighted elapsed
  time on timed, scored articles by their weighted exact record matches.

## Paired comparisons

The optional JSON plan names the comparisons before scoring.

```json
{
  "seed": 1, "draws": 2000, "adjacent_levels": true,
  "contrasts": [{
    "name":"A minus B",
    "cells":[{"condition":"A","level":0},{"condition":"B","level":0}],
    "outcomes":["flag","accuracy","false_positive_rate","seconds"]
  }]
}
```

Two cells estimate the first minus the second. Four cells subtract the
second pair's difference from the first. Each cell may specify a variant.
Use `nested: true` only for nested draws. The smaller selection probability
then governs the pair. Automatic adjacent comparisons assume nested samples.
A paired estimate uses only articles with that outcome in all cells. Rates
change in percentage points. `exact_` outcomes compare the entire set for
a field or record and exclude two empty sets. Error transitions compare
the first cell to the second. Bootstrap intervals use the 2.5th and 97.5th
percentiles of resampled article IDs and require at least two paired articles.

Additional optional plan arrays cover the pilot comparisons.

- `ensembles` entries specify `name`, `level` and `members` (condition names).
  A strict majority of all scheduled members must agree on each whole claim.
  Only an explicit negative majority yields an empty result. Each voted field
  can use a matching passage supplied for that item by a contributing member.
  Cost sums member seconds and voting time.
- `family_panels` entries specify `members`, `level` and optional `variant`.
  Ten seeded orders and all cyclic rotations measure changes at each size.
  Average over eligible orders within each article before resampling.
- `precision_panels` entries specify `checkpoint`, `level` and `settings`.
  Each setting specifies `condition`, `window` in tokens, `format`, expected
  `model_digest` and measured `bits_per_weight` if available. Comparisons
  cover Q4 minus Q8, the change from the 16K contrast and adjacent changes
  per measured bit. Common-panel means use complete cases across all listed
  settings. Unavailable formats remain absent. Interpretation requires
  matching run digests and `actual_window`, `gpu_placement` set to `full`
  and panel `verified` flags for `source_weights`, `tokenizer`, `template`,
  `decoding` and `gpu_placement`. The known Gemma 4 12B and 31B and Qwen3.5
  27B package differences always restrict comparisons to deployments.

## Pilot analyses

The pilot plan restricts precision and cost comparisons to the detailed
subset. It compares 16K three-size ensembles with the closest triple of
other distinct model families and the closest single model, separately for
Q4 and Q8. Selection uses mean summed inference seconds on the same complete
articles, before voting. A relative gap above 10% leaves the comparison
unmatched. Reported ensemble costs also include measured voting time.

For settings with at least three measured precisions, the analysis fits
linear and quadratic terms in bits per weight centered on 16K Q4.
Models include an article random intercept and interactions with categorical
window size. Binary outcomes use a logit link and positive time and memory
use a Gamma distribution with log link. Coefficients begin with the 16K
intercept and slopes, followed by differences for each larger window.
Predictions are conditional on a zero random intercept at observed settings.
The likelihood uses inverse article selection weights and 15 adaptive
Gauss–Hermite nodes. A second evaluation with 31 nodes checks stability.
Constant binary cells, deficient rank and unstable fits retain paired
estimates only. Unverified provenance limits interpretation to deployment
differences. At 16K, pooled contrasts average checkpoints within releases
and then average releases on a common article panel.

## External agreement

Append `--noaa` to read only the verified annual Storm Events details files.
For original L5–L8 claims the analysis resolves an explicit area and state
against the distinct county and zone names in the details files. It accepts
state names or postal codes, full ISO or English dates with a year, and
exact event-type names after case and whitespace normalization. Ambiguous
locations, relative dates and unspecified hazards remain unresolved. No
outlet location or publication date is substituted. A separately normalized
`noaa` object may instead supply `state_fips`, `cz_type`, `cz_fips`,
`event_type` and an ISO `date`. It requires the same jurisdiction,
county or zone type and code, event type and a date within the event interval.
It returns insufficient, unmatched, ambiguous or unique candidate status.
Only a unique candidate with an explicitly comparable `event_total_usd` and
`damage_type` of `property` or `crops` permits a comparison of totals.
Unmatched claims remain unresolved. No benchmark result changes extraction
scores. Candidate counts are per reported claim and may repeat across models.

The [synthetic tests](../test/validation_tests.jl) include complete examples
with reference records, negative controls, precision panels and NOAA fixtures.
