# AGENTS.md — Extreme Weather Damage Extraction: Feasibility Test

## What this repo does

Test whether a **prompted LLM** can extract extreme-weather damage data from news articles
accurately enough to be useful, validated against damage records that already exist.

If it can, the method extends damage data to places, languages and periods where no damage
database exists. That is the contribution. Nothing else needs building.

If it cannot, the failure is diagnostic: it says which fields and which languages fail, and
that tells a corpus-building effort where to go. Design notes for that path are parked in
`notes/fine-tuning-dataset-design.md`.

**Test before building.** A fine-tuning corpus is months of work producing training data for
a model that may not need training. This test costs days and settles the question.

## The design

1. Take articles and damage records covering the **same place and period**.
2. Run a carefully crafted prompt over the articles with local models.
3. Compare what the model extracted against the records.
4. Report agreement per field, per language, per region.

The damage database is the ground truth. **No hand-annotated gold set** — if the model says
three dead and the record says three dead, that is a validation, and nobody needs to read the
article. Humans read only the disagreements, and only to adjudicate them.

Agreement where records exist is the evidence that extraction is trustworthy where they
do not.

## Approach — protocol-based extraction

This follows the method behind prismAId, alembica and revAIse — separate projects, but they
set the standard this one is held to:

- **The configuration is the protocol.** Prompt, schema, model, parameters and thresholds
  live in a versioned config file, not in code and not in a chat log. Anyone can re-run it.
- **Extraction is schema-driven.** A declared set of fields with defined meanings and an
  explicit failsafe for absent values — not free-form summarisation.
- **Provenance is recorded, not asserted.** Every run stores which model, which prompt
  version, which config. A reproducibility claim should be machine-checkable.
- **Open by default.** Config, code and results publishable; the method verifiable by someone
  who was not there.

Where those projects fit the need directly they can be reused rather than reimplemented —
alembica already does structured LLM extraction with a self-hosted provider for local models,
and revAIse already models run provenance. That is a convenience, not a commitment. Nothing
here depends on them.

## Steps

### 1 — Damage records
NOAA Storm Events (NCEI) bulk CSV, one bounded region and period. It is the starting point:
continuous records across the whole size range, no severity threshold, sub-national (county
or NWS zone), with damage as values. Parse `DAMAGE_PROPERTY` / `DAMAGE_CROPS` coded strings
(`10.00K`, `1.5M`) on ingest. Link on `episode_id`, not `event_id` — an article describes an
episode, a row is one event in one county.

Extend to other sources only through the criterion in `notes/`, never because a dataset is
well known or convenient.

### 2 — Articles
News covering the same region and period, whole documents with publication date and outlet.
Corpora distributed as shuffled or sorted sentences, samples, or concordance-only search are
unusable — verify structure before ingesting.

### 3 — Extraction schema
A declared field set, in decreasing reliability:

- `deaths` — integer, near-universally defined, normally stated plainly
- `injuries` — definitionally slippery, often vague ("several injured")
- `damage_direct` — physical asset destruction; currency, valuation date and hedging all vary
- `loss_indirect` — foregone flows (business interruption, closures, lost season); no damage
  database records it, so it is validated only qualitatively

Plus, per record: **place as written**, **date as written**, and an **evidence quote** for
every non-null value.

### 4 — Prompt
Persona, task, `definitions` (what counts as a death, an injury, direct
damage), `example`, and `failsafe` — the last matters most, since it is what stops the model
inventing values rather than returning empty.

### 5 — Run
Local models through an OpenAI-compatible endpoint. Temperature low for replicability.
Run more than one model — disagreement between them is a
useful signal about which fields are hard. Record provenance for every run.

### 6 — Compare
Match extractions to records on place and date. Before calling anything an error:

- **Sort disagreements by publication lag.** Death tolls rise for days. An article at T+1
  saying three dead against a record closed at T+30 saying twelve is a *correct extraction*,
  not a miss.
- **Check admin granularity.** A regional figure against a county record is not a mismatch.

### 7 — Report
Per field, per language, per region, **never pooled** — a pooled number would be the
dominant language wearing a global label. Include agreement, disagreement-by-lag, and cases
where the article reports damage no record contains.

## Rules that must not be violated

1. **Damage, not hazard — and never feed hazard data in.** No Copernicus, EFAS, EFFIS, ERA5
   or reanalysis as input, and none for candidate selection. Conditioning damage extraction
   on hazard data destroys the independence that makes damage and hazard usable as separate
   variables in any later analysis. Physical characterisation, if needed, comes from what the
   article says.
2. **Extract what the article asserts, not the final official toll.** The model reports the
   article's claim. Comparison against a later record is a measurement of lag, not of error.
3. **Size neutrality.** Small, medium and large events count equally. Every filter — relevance
   screening, confidence cutoffs, match rules — is a place a severity threshold can creep back
   in. Measure each filter's behaviour by magnitude decile. A confidence cutoff that
   correlates with event size is a damage threshold under another name.
4. **Evidence or nothing.** A value without a supporting quote is not a value. This is the
   hallucination defence and it is checkable by script: does the quote appear in the article,
   does it support the number.
5. **Zero is not silence.** `injuries: 0` with evidence "no one was hurt" is a measurement.
   `injuries: null` with no evidence is missing data. Aggregating these together
   systematically understates damage.
6. **Place and date as written.** Resolution to admin codes and currency conversion happen
   downstream, deterministically. Requiring the model to emit a NUTS or FIPS code would stop
   it ever generalising to a country it has not seen.
7. **One article yields zero or more records**, each with its own place and date. Assembling
   records into events is deterministic post-processing, not the model's job — and that is
   why each record must carry place and date, or deduplication is impossible.

## Deliberately out of scope

- **Fine-tuning, and any corpus built for it.** Parked in `notes/`. Revisit only if this test
  says prompting is insufficient.
- **Model architecture, size, family, serving runtime.** Nothing is decided; nothing here
  presupposes anything.
- **Threshold-based disaster databases** (EM-DAT and kin). Entry criteria mixing damage
  counts with declared emergencies and international appeals make inclusion track state
  capacity and political salience as much as damage — a censored sample whose selection
  mechanism correlates with the quantity being measured.
- **Event assembly, hazard joins, downstream analysis.**

## Conventions

- Dates ISO 8601; raw source values preserved.
- Language codes BCP-47.
- Every run records model, prompt version and config version.
- Data lives outside the repo (large); a manifest recording source, URL, snapshot date and
  checksum lives inside it.
- Implementation in Julia where code is needed.

## Notes

`notes/fine-tuning-dataset-design.md` — parked corpus design. Contains the source selection
criterion, the direct/indirect loss split, the place × period source analysis, and the
methodological rules above in fuller form.
