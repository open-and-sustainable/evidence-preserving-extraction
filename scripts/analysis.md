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

## External agreement

Append `--noaa` to read only the verified annual Storm Events details files.
For original L5–L8 claims with place, time and cause, supply a separate
`noaa` object containing normalized `state_fips`, `cz_type`, `cz_fips`,
`event_type` and an ISO `date`. These keys must describe the reported event.
The analysis performs no geocoding. It requires the same jurisdiction,
county or zone type and code, event type and a date within the event interval.
It returns insufficient, unmatched, ambiguous or unique candidate status.
Only a unique candidate with an explicitly comparable `event_total_usd` and
`damage_type` of `property` or `crops` permits a comparison of totals.
Unmatched claims remain unresolved. No benchmark result changes extraction
scores. Candidate counts are per reported claim and may repeat across models.

The [synthetic tests](../test/validation_tests.jl) include complete examples
with reference records, negative controls, precision panels and NOAA fixtures.
