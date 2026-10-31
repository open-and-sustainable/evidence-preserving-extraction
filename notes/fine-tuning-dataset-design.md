# Fine-tuning dataset design — PARKED

Design notes for building a fine-tuning corpus for damage extraction, developed
2026-09-14/15. **Parked, not abandoned.**

Superseded by the feasibility test in `AGENTS.md`. The reasoning: building this corpus is
months of work whose product is training data for a model that may not need training. The
prompted-model baseline has to be measured first. If prompting proves insufficient, this
document is where the corpus design resumes.

Much of it survives regardless of that outcome — the damage/hazard independence principle,
the direct/indirect loss split, size neutrality, the source selection criterion, the
publication-lag rule, and the place × period analysis are all method, not architecture.

What is specific to the fine-tuning path and should be read with care: the span-projection
machinery (Stage 5), character offsets, BIO/tokenizer conventions, and the encoder-era
framing of the B1/B2/B3 buckets. Those were written for a token-classification model and do
not carry over to a prompted or instruction-tuned LLM.

---

# AGENTS.md — Extreme Weather Event Extraction: Training Data Preparation

## Project context

Goal: train the lightest possible multilingual model that extracts extreme-weather
**damage and impact** data from news text into a fixed variable schema.

**Model architecture is undecided and out of scope for this repo.** No backbone, model
family, parameter count, head configuration, serving runtime or hardware requirement is
prescribed here. None of it has been agreed, and nothing downstream of this repo may be
inferred from this document.

The dataset is built **architecture-neutral**: character offsets, normalised values,
categorical labels and match status. That representation serves span extraction, sequence
classification and generative training equally, which is why offsets are stored rather than
BIO tags, and why match status is recorded rather than a training mask.

### Where model choice would touch dataset preparation

Three places, and each is an **open decision to be taken from scratch** — not inherited, not
defaulted:

1. **Document segmentation.** Whether articles are stored whole or windowed around event
   mentions depends on the context length available. This is the one genuinely forcing
   dependency: a short context obliges segmentation, and segmentation is irreversible once
   applied. Store whole documents until it is decided.
2. **Representation of unmatched fields.** Whether a field absent from the text becomes a
   masked label, an omitted key, or an explicit null is a training-time choice. Stage 5 must
   therefore record only the *status* (`exact` | `normalised` | `none`) and never bake in a
   training convention.
3. **Categorical versus extracted fields.** Whether a field is predicted as a class or
   emitted as text is a model-side decision. Stage 0 records whether a value is present in
   the text; it does not assign that value to a prediction mechanism.

Everything else in this repo is invariant to the choice. If a fourth dependency is
discovered, it goes in this list and is decided explicitly, not assumed.

Implementation language (decided): **Julia**. This repo is data engineering — CSV/JSONL
ingest, normalisation, blocking, string projection, LLM API calls — and none of it needs
the Python ML stack, which lives downstream with training. The deliverable is JSONL, so
this choice does not constrain training. See `## Conventions` for the Unicode offset rule,
the one place the choice can silently corrupt the corpus.

**This repo covers dataset construction only. Model training is downstream, and nothing
here may assume its outcome.**

## What the model extracts: damage, not hazard

The hazard side of an event — what happened meteorologically, where, when, how intense —
is measured far more accurately by Copernicus EMS, EFAS/GloFAS, EFFIS, EDO and reanalyses
(ERA5) than it could ever be recovered from news prose. **Do not spend model capacity on
it.** The extraction target is the damage and impact assessment: deaths, injured, missing,
displaced, buildings damaged/destroyed, economic loss, people affected.

Fields therefore carry a **role**, which is a different axis from the B1/B2/B3 buckets:

- **target** — damage/impact variables. The deliverable. The extractability finding
  is computed on these fields alone.
- **join key** — event type, date, admin unit. Still extracted from text, because at
  inference an article arrives with no record attached and damage figures must be
  attributed to a place and a time. Cheap to include (they are B1 anyway), but they do not
  drive the architecture decision.
- **hazard** — magnitude, wind speed, precipitation, return period. **Not extraction
  targets.** Obtained by joining the event to Copernicus/reanalysis. If these land in B3,
  it costs nothing.

Consequence for the bucket analysis: report alignment rates separately by role. A pooled
rate that puts hazard fields in the denominator understates real extractability.

### The rule that protects the damage labels

**The model extracts what the article asserts, not the final official toll.** Death tolls
and loss estimates rise for days or weeks after an event. An article published at T+1
saying "three dead" is correct about what it asserts; the DesInventar or NOAA record
closed at T+30 may say 47. Training that article against 47 teaches the model to emit
numbers that are not in the text — the exact failure this architecture is supposed to make
impossible — and it will also mark `deaths` as B3 when it is in fact the most reliably B1
field in the schema.

This is the single largest threat to the bucket measurement under the damage framing.
Mitigation in Stage 5.

## Size neutrality

Small, medium and large events count equally and are treated indistinctly. This is why
DesInventar is in and threshold databases are out — but dropping a threshold database does
not by itself produce an unbiased corpus. This pipeline contains at least four filters that
will reintroduce a size threshold if left unexamined. The requirement is therefore not
"no bias", which is unachievable, but: **never choose a filter threshold in a way that
correlates with event size, and measure the size-dependence of every filter that remains.**

Where size bias enters:

1. **Recording practice.** DesInventar has no severity threshold by design, but recording
   completeness still varies by country and by period. No threshold is not the same as no
   size-dependent recording. Characterise it per national install rather than assuming it.
2. **News coverage (Stages 3–4).** Small events may have no article at all. This is a
   news-side selection effect and it is not fixable — you cannot link an article that does
   not exist. It can only be measured and reported.
3. **Link confidence (Stage 4).** The dangerous one. Large events produce explicit prose
   ("the flood killed 40 people in X"); small events produce vague prose. If verification
   confidence correlates with event size and low-confidence links are dropped, **the drop
   rule silently recreates the severity threshold that excluding EM-DAT was meant to
   remove.** A confidence cutoff is a damage threshold wearing a different name.
4. **Spurious-match filtering (Stage 5).** Small values collide more: "2" appears
   everywhere in running text, "1,247" does not. Aggressive spurious-match filtering
   therefore discards disproportionately many *small* values, while loose filtering injects
   disproportionately more noise into them. Either setting produces size-dependent label
   quality, so the setting must be chosen and reported with that in view.

**Required artefact: a size-stratified funnel table.** For each target field, magnitude
decile × (records, candidates generated, links verified, links accepted, spans projected),
with an explicit zero bucket — a large share of DesInventar records will be zero on any
given field. This makes residual bias visible instead of assumed absent, and it is the
evidence that none of the filters above were tuned toward large events.

Do not stratify on a single composite severity score. The weighting would itself embed a
judgment about which damage matters, which is the thing being avoided. Stratify on each
target field's magnitude separately.

## Extractability constraint driving the whole pipeline

Extraction that is faithful to its source can only report values the source states. A
variable whose value is never written in the article cannot be produced from that article
without fabricating it — and a damage figure that was invented is worse than no figure.
This holds independently of what is eventually trained. Therefore the dataset build must
**measure** how much of the target schema is actually recoverable from text, and report it.

Classify every field in the target schema into exactly one bucket:

- **B1 — verbatim/near-verbatim** in source text
- **B2 — not literal, but deterministically derivable** from values that are present
  (unit/number/date normalisation, sums of stated partials, admin region from a stated
  place name + gazetteer)
- **B3 — requires genuine interpretation** to produce a value not recoverable by rule

Categorical fields (event type, severity band, confirmed vs forecast) are exempt from this
test. Their value is a classification of the article rather than a quantity stated in it, so
"is it written in the text" is not a meaningful question for them.

Reporting rule — structure fixed, thresholds preregistered (see the preregistration
section). Applies to `target` fields only.

- **`deaths` and `injuries` are the headline fields.** Both are integer people-counts with
  the same extraction shape. Each is reported against its own floor; they are **not
  averaged**, because averaging is what lets one mask the other.
- **`damage_direct` is measured and reported but is not a headline field.** It carries a
  reported floor: falling below it does not fail the project, but it does force an explicit,
  documented decision for that field rather than a silent pass.
- **Results are reported per field, never collapsed to one number.** The target fields sit
  at different points on the B1→B3 spectrum by construction (Stage 0), so a single figure
  would describe none of them.

The output is a finding about the data: for each target field, per source and per magnitude
decile, how much of it is recoverable from text and how much is not. What that finding
implies for anything built downstream is decided downstream, from scratch, and is not
prejudged here.

## Preregistration of the extractability finding

The finding rests on numbers produced once, late, by Stage 5. That is exactly the situation
where a threshold drifts to meet the result. **The reporting rule is therefore publicly
preregistered before those numbers exist**, on OSF Registries (Open-Ended Registration,
which accommodates non-experimental designs), with a timestamped DOI. Public, because the
claim — that these fields are or are not recoverable from news text — is one other people
should be able to check was not retrofitted after the fact.

### Timing

The preregistration window opens after Stage 0 and closes **before Stage 5 runs on the
decision slice**. It cannot be written earlier: it needs the field list and role
assignments. It must not be written later: by then the alignment rate exists and the
commitment is worthless.

Stages 1–4 may run inside the window, and so may Stage 5 **on the calibration slice only**
— that is what the calibration protocol below is for. The boundary that matters is not
Stage 5 as a whole but the decision slice, which stays untouched until registration is
filed.

### Calibration protocol

Thresholds set with no idea whether typical alignment runs at 60% or 98% are either
trivially passed or impossible to hit. But inspecting the distribution and then choosing a
threshold is choosing one whose outcome is already known, which is what preregistration
exists to prevent. Calibration is therefore permitted **only across a data-level split**,
not merely an analysis-level one.

**The split.** Partition NOAA **by episode**, once, with a recorded seed: a calibration
slice and a decision slice. Thresholds are informed by data of the same kind, never by the
data the decision is made on — the same logic as tuning on dev and reporting on test. The
split is recorded in the registration and never moved.

**Order of operations.** This sequence is itself part of the commitment:

1. Fix the field list, the `role` assignments and the denominator definition.
2. Draw the split.
3. Calibrate on the calibration slice. Normalisation rules, spurious-match constraints and
   matching logic may be iterated freely here — that is what the slice is for.
4. Freeze the normalisation rules; set the thresholds.
5. Register.
6. Run the bucket analysis on the decision slice.

Step 1 must precede step 3. If the field list is still open during calibration, calibration
becomes a search for which fields to drop, and the exercise is worthless.

**What calibration is for: diagnosis, not the rate.** For each target field and magnitude
decile, record the share of `exact` / `normalised` / `none`, and for every `none`, which of
three causes applies:

- the value is genuinely absent from the text → real B3 evidence
- the value is present but normalisation failed to match it → **a bug, not a finding**
- the spurious-match filter removed a correct span → a tuning problem

This distinction is the entire justification for calibrating. Without it the bucket analysis
returns one number — say 72% — with no way to tell whether that is an architectural finding
or a broken regex, and that number decides the project. Also record candidate spans per
record (spurious-match pressure), and for `damage_direct` the share of mentions carrying a
currency or scale word and the share that are hedged.

**Sizing.** A few thousand episodes suffices; at n ≈ 2000 the standard error on a proportion
is about one percent. **Stratify the calibration slice rather than sampling at random**,
deliberately oversampling the magnitude tails — high-damage events are rare and a random
draw would contain almost none. The slice characterises shape per decile, it does not
estimate a population rate, so oversampling helps. On the decision slice, set a minimum cell
size below which a (field × decile) cell is reported but does not gate; `damage_direct` in
the upper deciles will be thin.

**Scope: NOAA only.** NOAA narratives are NWS prose, not journalism, and news text will
almost certainly align worse — more hedging, more vagueness, more unrelated numbers nearby.
NOAA-calibrated thresholds are therefore optimistic for news. This registration fixes
thresholds for the **NOAA architecture decision only**, which is consistent with the
milestone ordering anyway. News-side thresholds are a later amendment, set once that corpus
exists; fixing them now, for data nobody has seen, is precisely what this document exists
to prevent.

### Frozen at registration

1. The field list, each field's `role` (`target` | `join_key` | `hazard`), and the
   target/hazard boundary. This boundary is load-bearing — the headline rate is computed on
   `target` fields alone, so moving a field to `hazard` after seeing results would move the
   number. Fix it first.
2. The normalisation rules used for matching. They determine B2 versus B3 directly.
3. The denominator: absence types (1) and (2) from Stage 0 are excluded; only `match: none`
   counts as evidence about span-extractability.
4. The reporting unit: per (field × source), never pooled.
5. **The criterion.** Structure is settled (see the architectural constraint section):
   `deaths` and `injuries` gate via separate per-field floors, never averaged;
   `damage_direct` is reported against a floor that triggers a documented decision rather
   than a pass/fail; per-field architectures are permitted. **The threshold numbers remain
   open** and are fixed at registration time from the calibration slice (see Calibration
   protocol) — the cheapest moment, because no number from the decision slice yet
   exists to rationalise toward. This subsumes the old 70–90% band, which named neither the
   fields, the measurement, nor a passing value.
6. Gold-set discipline: Stage 7's annotation guidelines are written and its test set
   annotated *before* the bucket analysis runs, and the set is not inspected until the
   architecture is locked.

### Explicitly not frozen

The pipeline. Adapters, blocking keys, the linker, prompt versions, per-country schema
handling — all remain free to change, because dataset construction is legitimately
iterative and national DesInventar installs will produce surprises. Preregistering the
pipeline would buy discipline at real cost for no benefit. **What is frozen is how the
number is read, not how it is produced.**

### Amendments and deviations

If something frozen must change, register a dated amendment with its rationale rather than
editing silently. The bucket analysis report states its results against the preregistered
plan and lists every deviation. An amendment made before Stage 5 runs is ordinary research
practice; one made after is a finding about the researcher, not the data.

## Data sources

### Selection criterion — sources are derived, not proposed

**NOAA Storm Events (NCEI) is the fixed starting point.** Every other source enters this
project only by passing the test below. No source is admitted because it is well known,
large, high quality, or convenient, and none is admitted because someone named it.

A candidate qualifies only if **all four** hold:

1. **It records damage as values.** The target fields (`deaths`, `injuries`,
   `damage_direct`) as numbers, not categories, bands or presence flags.
2. **Sub-national granularity**, with an admin code that resolves to a real unit.
3. **Place × period overlap with obtainable news text.** The regions *and* years it covers
   must intersect a news corpus that is whole-document, carries publication date and outlet,
   and can actually be acquired. Both halves. A damage source with no matching text
   contributes nothing linkable; a corpus with no matching damage records contributes no
   labels.
4. **No severity threshold.** Continuous records across the whole size range
   (see Size neutrality).

Apply the test in that order and stop at the first failure — test 3 is the expensive one and
tests 1, 2 and 4 are cheap.

**The source list is an output, not a premise.** It is re-derived whenever a new loss
database or news corpus becomes available, and it is expected to change. The sections that
follow are the sources satisfying the criterion as of the current snapshot date, each of
them replaceable.

**Do not add a source to this document without showing it against the four tests.** A named
dataset with no criterion trace is not a proposal, it is noise.

### NOAA Storm Events (NCEI) — the fixed starting point
- Bulk CSV, 1950–present. Three file types per year: `details`, `locations`, `fatalities`.
- **Critical shortcut**: `episode_narrative` and `event_narrative` are NWS-written free
  text in the same row as the structured fields. This is a pre-aligned text+record corpus
  requiring no linking. Build and validate the extraction model here first.
- **Link on `episode_id`, not `event_id`.** A news article describes an episode; a row is
  one event in one county/zone. Linking article→event directly creates false ambiguity.
- Geographic granularity varies by type: small-scale (tornado, thunderstorm wind, flash
  flood, hail) recorded by county; large-scale (heat, cold, drought, flood, tropical,
  winter weather) by NWS forecast zone. Zone names do not match article place names cleanly.
- `DAMAGE_PROPERTY` / `DAMAGE_CROPS` are coded strings (`10.00K`, `1.5M`) — parse on ingest.
- **Limitation: US-only, English-only.** Provides no multilingual signal.

### DesInventar (UNDRR) — derived: passes 1, 2, 4; test 3 per country
- No severity threshold, so it captures the small and medium local events that
  catastrophe-scale databases exclude.
- Sub-national admin level; fields include date, location, event type, deaths, injured,
  missing, houses damaged/destroyed, affected, economic loss.
- **Distributed, not one database**: public servers at desinventar.net (Asia/Africa) and
  desinventar.org (Americas), plus country-specific installs (Indonesia, Turkey, Sri Lanka)
  and private datasets posted periodically. Update cadence varies from real-time to
  once or twice a year.
- National datasets often in local language — the main multilingual asset.
- Expect heterogeneous schemas per country. Write a per-country adapter to the canonical
  record schema; do not assume field parity.
- Under the damage framing this is the **primary label source**, not a supplement: it is a
  loss database at sub-national granularity with no severity floor.
- **Use it across the whole size range indistinctly.** The absence of a severity threshold
  is the reason it is here, but recording completeness still varies by country and period,
  so no-threshold is not the same as unbiased. Characterise per-install completeness rather
  than assuming it, and see Size neutrality for the filters downstream that would otherwise
  reimpose a threshold.

### European loss data — derived: passes 1, 2, 4; test 3 from 1980

The trained model is applied in Europe, so European damage records matter twice: they
supply training pairs in the deployment languages, and they are the only basis for
measuring performance where the model will actually run.

**JRC Risk Data Hub** (European Commission, Joint Research Centre)
- Disaster losses and damages across Europe since 1980, with an event explorer giving the
  areas affected per event. Over 2400 natural-hazard events in the last 30 years.
- Sub-national, organised on NUTS. Population losses and economic losses.
- Openly accessible through the Risk Data Hub API — no scraping, no licence negotiation.
- The closest European analogue to DesInventar, and the general-purpose European source.

**HANZE v2.1** (Historical Analysis of Natural Hazards in Europe)
- **Floods only** — riverine, pluvial, coastal and compound — but deep: 2521 events across
  42 European countries, 1870–2020.
- Impact fields: area inundated, fatalities, persons affected, economic loss. At least one
  impact statistic per event, which is the property this project needs.
- Spatial footprint on more than 1400 sub-national units, essentially NUTS-3, recorded
  against both 2010 and 2021 boundary definitions — pick one and record which.
- Open: downloadable from 4TU, browsable at naturalhazards.eu.

**National databases**, for countries needing finer granularity than NUTS-3: BDHI (France),
the Sistema Informativo sulle Catastrofi Idrogeologiche (CNR, Italy), the Catálogo Nacional
de Inundaciones Históricas (Spain), the Swiss flood and landslide damage database.
Comprehensive public national loss repositories are rare in Europe and those that exist
skew to flood and landslide. Treat them as per-country adapters, as with DesInventar.

**Two cautions.**

*HANZE is compiled partly from news reports*, among 800+ sources. For distant supervision
that is not a defect — the whole premise is that the value appears in the text. But it means
**HANZE is not independent ground truth for evaluation.** A model scored against HANZE-
projected labels may be reproducing the compilers' extraction conventions rather than
extracting correctly. Stage 7's hand-annotated gold set is what settles that, and this is a
second, independent reason it is non-negotiable.

*Granularity differs from NOAA.* NOAA small-scale events are county-coded; Risk Data Hub and
HANZE are NUTS-2/NUTS-3. NUTS-3 is coarser than a US county in some member states and finer
in others, so Stage 3 blocking needs a per-source geographic resolution, not one rule. Record
the admin system per source rather than normalising everything to a single hierarchy.

### Copernicus EMS and reanalyses — hazard ground truth, never an extraction target
- Not loss databases. Rapid/Risk & Recovery Mapping activations carry `EMSR###` IDs with
  event type, date, country, affected area. EFAS/GloFAS (flood), EFFIS (fire), EDO
  (drought). ERA5 and equivalent reanalyses supply the meteorological variables.
- Two uses, both upstream of the text: precisely dated + geolocated anchors for candidate
  generation across languages, and the authoritative hazard characterisation that the
  model is explicitly relieved of predicting.
- **Damage variables never come from here.** They come from the news text or a loss database.

## Pipeline

### Stage 0 — canonical schema
Define the target variable schema once, as a versioned file. Every source adapter maps
into it. Record for each field: **role** (`target` | `join_key` | `hazard`), type, whether
categorical, definition, normalisation rules, per-source availability, and bucket
(assigned in Stage 5, not guessed now).

#### Target field priority

The damage variables are ordered by relevance, by cross-source consistency, and inversely
by uncertainty — the same ordering on all three axes:

1. **`deaths`** — an integer, near-universally defined, present in every loss source, and
   normally stated literally in news text. The anchor field. Residual definitional drift is
   limited to NOAA's direct/indirect split.
2. **`injuries`** — definitionally slippery (treated vs hospitalised vs "injured"),
   reporting thresholds vary by source and by outlet, frequently undercounted, and often
   stated vaguely in text ("several injured").
3. **`damage_direct`** — destruction of physical assets: capital stock, buildings, crops,
   infrastructure. Worst of the three on every axis: currency, valuation date, insured vs
   total, estimated by different actors at different times, frequently an order-of-magnitude
   guess. In news it carries maximal hedging.
4. **`loss_indirect`** — foregone economic flows: business interruption, lost output,
   infrastructure downtime, an agricultural or tourism season written off. **No loss
   database supervises this field** (see below). Carried, but on different machinery.

Terminology follows the Sendai Framework and the DaLA/ECLAC stock-versus-flow distinction,
which is also why the field is not called `economic_loss`. Sendai **Target C is explicitly
direct-only** — "the monetary value of total or partial destruction of physical assets
existing in the affected area" — with total economic loss defined as direct plus indirect.
NOAA's `DAMAGE_PROPERTY` / `DAMAGE_CROPS` are literally damage in this sense.

**The supervision asymmetry is the reason this split belongs in Stage 0 and not downstream.**
`damage_direct` is supervised by both loss sources. `loss_indirect` is supervised by neither:
NOAA records no indirect losses at all, and DesInventar's economic loss field is aligned to
the Sendai direct framing. Catastrophe-scale databases that do carry a nominally total figure
are out of scope here, and would be unsafe to merge in any case — such a field is an unknown,
source-varying mixture of direct and indirect rather than a clean quantity. That is not
absence but the false unification this section warns about, and it is undetectable once merged.

Consequence: distant supervision cannot produce numeric `loss_indirect` labels, so a
supervised span labels for it would be empty. But news text does discuss indirect
impact constantly, just unquantified — "the port stayed shut", "businesses closed for three
weeks", "the season is lost". The tractable target is therefore **categorical, not numeric**:
a multi-label `indirect_impact_type` (`business_interruption` | `infrastructure_downtime` |
`agricultural_season_loss` | `tourism` | `none`) recorded as a categorical label, which
needs no value alignment and is explicitly exempt from the B1/B2/B3 test. A numeric
`loss_indirect` span is emitted only where an article states a figure, and is reported as
sparse rather than gated.

This split is free to make now and impossible to make later. Once Stage 5 has projected
everything onto a single `economic_loss` label, the distinction is gone from the labels and
no amount of downstream modelling recovers it.


`deaths` and `injuries` gate the architecture decision; `damage_direct` is reported against
a floor but does not gate. Secondary target fields (`missing`, `affected`, `displaced`,
`houses_damaged`, `houses_destroyed`) are carried where a source supplies them, but do not
gate either.

**This ordering is also, approximately, the B1→B3 ordering**, which is why it belongs in
the decision rule and not only in the schema. `deaths` is almost always a literal number in
the text. `damage_direct` is B2 at best — amount plus currency plus scale word, "5 millones"
— and frequently B3, either no figure at all or "extensive damage". The three target fields
are therefore not interchangeable, and a single pooled alignment rate over them averages a
field that will pass with a field that may fail. See the preregistration section.

Note the compounding: the field ranked least consistent across sources is also the field
needing the most adapter work (Stage 1), the most projection machinery (Stage 5, two spans
plus qualifier plus statement date), and the longest revision tail — loss estimates revise
upward for months, far longer than death tolls, which makes the as-of matching rule matter
most exactly where it is hardest to apply.

Build the schema as a **union with explicit nullability**, not an intersection — an
intersection of NOAA and DesInventar leaves almost nothing. Sparse coverage is
fine. What is not fine is failing to distinguish three different kinds of absence:

1. field absent from the source schema entirely (NOAA has no `affected`, no `missing`)
2. field present in the source but empty for this record — and for NOAA decide explicitly
   whether an empty `deaths` means 0 or unknown; it records explicit zeros for most rows
3. field has a value that is not written in the article — Stage 5's `match: none`

Only (3) is evidence about span-extractability. Let (1) fall into `unmatched_fields` and
the bucket analysis measures source coverage instead of extractability. Keep them in
separate keys, and **compute alignment per (field × source), never pooled** — a field
measured on 200k NOAA rows and 3k Indonesian rows is two measurements, not one.

**The bigger risk is false unification, not absence.** NOAA splits deaths into direct and
indirect; DesInventar does not. NOAA gives `damage_property` and `damage_crops` in USD at
event time; DesInventar gives economic loss in local currency on its own valuation
convention. "Affected" vs "displaced" vs "evacuated" vs "homeless"
drift the same way. Two sources with a field named `deaths` that mean different things is
worse than one source lacking it, because nothing flags it. Where definitions genuinely
differ, keep separate canonical fields and let the adapter decide; do not coerce at ingest.

### Stage 1 — ingest records
Per source, write an adapter → `records.jsonl`. Parse damage strings, normalise dates to
ISO 8601 UTC, resolve admin codes. Keep the raw source row under `raw` for audit.

### Stage 2 — ingest articles
Local news corpus → `articles.jsonl`. Required: publication date, outlet, language
(detect and store), full text, URL. Strip boilerplate before storing — projection offsets
must be against the exact stored text.

#### Source selection: driven by the damage records, not by corpus size

Corpus choice is a **place × period join against the damage records**, never a hunt for the
largest available text. A corpus that does not overlap a damage source in both dimensions
is worth zero regardless of size.

The binding constraint is NOAA's own narrative window. Storm Events runs 1950–present, but
`EPISODE_NARRATIVE` / `EVENT_NARRATIVE` exist only **from 1996**. Pre-1996 is tornado, hail
and thunderstorm wind only, and 1959–1992 narratives exist solely as scanned page images
from the printed *Storm Data* publications. Everything else must intersect 1996–present.

US local news inside that window:

| Source | Period | Scale | Text | Licence |
|---|---|---|---|---|
| CC-NEWS (Common Crawl) | Aug 2016– | 1000+ sites, ~50k art/day | full, WARC on S3 | free |
| NELA-Local | Apr 2020–Dec 2021 | 1.4M articles, 313 local outlets | full + **county metadata** | open, Harvard Dataverse |
| 3DLNews / 3DLNews2 | 1996–2024 | ~1M URLs (3DLNews2: ~4M articles), 14k outlets, 50 states | HTML text, sparse | CC BY-NC-SA |
| NewsBank / ProQuest TDM Studio | ~1980s– | 4500+ sources | walled garden only | commercial |
| Chronicling America | –1963 | millions of pages | full OCR, bulk | public domain |

**Dead ends, stated explicitly.** Chronicling America and `PleIAs/US-PD-Newspapers`
(~100B words, 1690–1963) are by far the largest open US newspaper corpora and are useless
here: they stop 33 years before the NOAA narrative window opens, and the 1950–1963
structured overlap is tornado-only with no narrative text. Do not spend time on them.

**The 1996–2016 gap is real and should not be chased.** NOAA has narratives and damage
records throughout, but no free dense news text covers it. 3DLNews nominally spans it, but
it was built by scraping Google and Twitter results: coverage per outlet-month is uneven
and unquantified, Twitter-derived queries begin only in 2006, and ~1M URLs over 28 years ×
14k outlets averages under three articles per outlet-year. Treat it as an **outlet registry
and seed list**, which is its genuinely valuable part, not as a corpus. The gap is otherwise
served only by NewsBank and ProQuest, which are structurally incompatible rather than merely
expensive — NewsBank forbids bulk download and runs analysis inside a walled garden on its
own servers, and Stage 5 must write character offsets against stored text.

Not chasing the gap costs little, because the architecture already makes it optional: the
bucket analysis runs on NOAA's pre-aligned narratives across the whole 1996–present set with
no news corpus at all. News text is needed only for genre transfer (NWS prose is not
journalism) and for multilingual coverage, and 2016–present serves both.

US plan, in order:

1. **1996–present, NOAA narratives** — the bucket analysis and extractability finding.
   No news corpus required.
2. **2020–2021, NELA-Local** — build and validate the Stage 3/4 linker here. It carries
   county-level metadata and NOAA small-scale events are county-coded, so blocking is
   near-exact rather than fuzzy. The short window does not matter for validating a linker.
3. **2016–present, CC-NEWS** — scale up once the linker is validated, filtering by domain
   against the 3DLNews outlet registry.

**Known selection bias to carry forward.** Local outlets have roughly county-sized coverage
areas. NOAA small-scale events (tornado, hail, thunderstorm wind, flash flood) are
county-coded and will block well; large-scale events (heat, cold, drought, winter weather)
are NWS-zone-coded and will block badly. The linked corpus will therefore skew toward
small-scale events. Acceptable for damage assessment, but it must be a stratification axis
in Stage 7, not a surprise discovered later.

**Catalogues.** General linguistic resource directories (`OpenCorpus` and similar: Leipzig,
Wikipedia, OANC) are the wrong tool. They list no newspaper corpora usable here and carry no
time-period field, which is the one dimension a place × period join needs. Select corpora
from the damage-record side first — the regions and years the records cover — then look for
text, never the reverse.

Applying that rule to the European sources: Risk Data Hub covers 1980–present and HANZE
1870–2020, so European news corpora from roughly 1980 onward have damage records to match
against, in the deployment languages. `clarin-eric/clarin-resource-families` indexes 53
European newspaper corpora and is the right triage list for licence, structure and period —
subject to the structure filter above, which several of them fail.

Prefer curated corpora over scraping. It removes the boilerplate-stripping step, which is
the one part of this pipeline with no good Julia equivalent (`trafilatura`), and it means
language is known from the source. Julia's language-ID packages (`Languages.jl`,
`LanguageIdentification.jl`) are fine as a sanity check but are weaker than fastText
`lid.176`; do not make them the primary signal.

**Corpus structure is a hard filter.** Newspaper corpora are frequently distributed as
shuffled or alphabetically sorted sentences, as samples, or as concordance search only —
copyright workarounds that destroy exactly what this pipeline needs. All are useless here:
projection needs whole documents with stable offsets, and blocking needs publication date
and outlet. Verify structure before ingesting anything, and treat a corpus advertised by
word count alone as unverified.

**Licensing.** CC BY-NC and similar block redistributing article text. Because this corpus
stores offsets rather than text, the released artefact can be offsets + doc IDs + a rebuild
script, with users fetching the corpora themselves. Do not let article text leak into
`training.jsonl`.

### Stage 3 — candidate generation (deterministic blocking)
Never let an LLM search the record set; generate candidates by rule first.
Blocking keys:
- publication date within 0–7 days after `begin_date`
- geography: state/admin unit + county/zone vs outlet coverage area
- event type mapped through a multilingual keyword lexicon

Blocking is the cost control: unblocked pairwise LLM verification is M×N.

### Stage 4 — LLM verification of candidate pairs
Ask for a structured verdict per pair: does this article describe this record?
Return `{linked: bool, confidence: float, evidence_sentence: str}`.
The evidence sentence is what makes the link auditable and citable.
- Store model name + prompt version on every decision.
- Linking decisions are a **stored artefact**, not regenerated per run. Reproducibility.
- Validate against a manually-checked sample before trusting the linker. Unvalidated
  linking errors propagate silently into every downstream label.
- Drop low-confidence links rather than training on them.
- **Set the confidence threshold without reference to event size, and report acceptance
  rate by size decile.** See Size neutrality: a cutoff that correlates with size is a
  severity threshold by another route.

### Stage 5 — project record values onto spans
For each linked pair, locate each field value in the article text using the Stage 0
normalisation rules. Emit character spans with a `match` status of
`exact` | `normalised` | `none`.

This single pass produces both the training labels and the B1/B2/B3 measurement.
**Run matching with normalisation applied, never raw string equality** — if the source
normalised values as it recorded them, B2 fields will look like B3 and be wrongly reported
as unextractable.

Projection noise handling (this is the main quality risk). Every rule here **records status
and never bakes in a training convention** — how each status is consumed downstream is an
open decision (see "Where model choice would touch dataset preparation"):

- `match: none` means *the value was not found in the text*. It does **not** mean the value
  is absent, and it does **not** mean the tokens are negatives. Those are three different
  claims and conflating them is the central error this stage can make. Record `none` and
  stop; do not emit a negative label for the span.
- Spurious matches (a bare number coinciding with a death count) → constrain by value type
  and by token proximity to the event mention. The strictness of this filter is
  size-dependent in effect — small integers collide far more than large ones — so record
  what it discarded by magnitude decile, not just how much.
- Multiple occurrences of the same value → keep the one nearest the event mention and record
  the others as `duplicate` rather than deleting them, so the choice stays auditable and
  reversible.

Damage-specific projection rules:
- **Match against the as-of value, not the final value.** Where the source carries revision
  history, match the figure current at the article's publication date. Where it does not,
  store `pub_lag_days` and treat `match: none` on a short-lag article as uninformative for
  the bucket analysis rather than as evidence of B3. See "the rule that protects the damage
  labels" above — this is what implements it.
- **Hedged and vague quantities are the normal case in news**, not an edge case: "dozens",
  "at least ten", "more than 100", "several". Extract the span verbatim and store a
  `qualifier` (`exact` | `at_least` | `approx` | `range` | `vague`). Forcing a point value
  turns B2 fields into apparent B3.
- **Economic loss is two spans** — amount and currency — plus the statement date. Currency
  and inflation normalisation is B2 only if the currency unit is itself extracted.
- **Sums of stated partials** ("five dead in the region, two of them in this town") are the
  main B2 case under the damage framing, and the main double-counting risk. Record the
  admin level each matched span refers to.

### Stage 6 — negatives and segmentation
- Add true negatives: weather articles with no reportable event, and articles about a
  real event stating none of the target variables. Without these the model fires on
  anything storm-shaped. Under the damage framing this is the common case, not a rare one:
  most weather coverage states no damage figures at all.
- Multi-event articles make projection ambiguous — the model cannot know which record a
  span belongs to. Either restrict to single-event articles or segment around event
  mentions before tagging.

### Stage 7 — splits and gold test set
- **Split by event, not by article.** The same event is covered by many outlets;
  row-level splitting leaks it across train and test.
- **Hand-annotate a span-level test set of a few hundred articles. Non-negotiable.**
  Evaluating against projected labels measures agreement with the matcher, not extraction
  quality, and makes systematic misses invisible.
- Stratify the gold set by language, by event type, by target-field magnitude decile
  (see Size neutrality), and by NOAA geographic coding (county vs NWS zone). Stage 2
  records why the linked corpus skews toward county-coded small-scale events; an
  unstratified gold set will hide both that skew and any residual size censoring.

### Stage 8 — metadata and release
Metadata is a **build output**, generated from the stage artefacts, never hand-maintained.
Hand-written metadata drifts from the data it describes within one release.

Three documents, stacked:

- **Croissant 1.1 (MLCommons)** — the machine-readable artefact. JSON-LD over
  `schema.org/Dataset`; loaded natively by TensorFlow, PyTorch, Dataverse and CKAN, and
  emitted by HuggingFace from dataset cards. Version 1.1 adds machine-actionable provenance
  and **structured usage policies for automated licence enforcement**, which is the right
  fit here: every source carries a different licence and the release is offsets plus a
  rebuild script rather than text. Use the Responsible AI extension (Croissant-RAI) fields
  for limitations and known bias.
- **Data Statement** (Bender & Friedman; v2 with McMillan-Major, 2021) — the prose
  companion, and the one that matters most for this corpus because it is built for language
  data: curation rationale, language variety, speaker and annotator demographics, text
  characteristics, provenance appendix.
- **Datasheet for Datasets** (Gebru et al.) — the general frame, if a funder or venue asks
  for it. Largely subsumed by the two above for this project.

Repository layer: DataCite for DOI minting via Zenodo or Dataverse; DCAT-AP if a European
catalogue is a deposit target. If a language-resource repository is ever a deposit target,
check its metadata schema requirements before committing to a directory structure rather
than after.

**The distribution model must be documented explicitly in all three.** Users download
offsets, document IDs and a rebuild script, not article text, and they must fetch the
source corpora themselves under those corpora's own licences. This is not obvious from a
file listing and will otherwise be reported as a broken dataset.

Required accompanying artefact: a **per-source licence and snapshot table** — source,
version, snapshot date, licence, redistribution terms, whether text may be included. The
Conventions rule that every artefact records code version and source snapshot date is what
makes this generatable rather than archaeological.

**EU AI Act note.** Article 53(1)(d) obliges providers of general-purpose AI models to
publish a training-content summary on the AI Office's mandatory template (in force
2 Aug 2025; models predating it by 2 Aug 2027), open-source providers included. A
A fine-tuned extraction model of this kind is **not** a GPAI model and this does not bind
the project.
But anyone training a GPAI on this corpus must name it in their template, so recording
provenance in a shape that slots into that template costs nothing and raises reusability.

## File formats

Store character offsets, not BIO tags. Offsets survive a tokenizer change; BIO does not.
Generate BIO at load time.

```json
// records.jsonl
{"record_id": "noaa:ep_60904", "source": "noaa", "event_ids": ["..."],
 "event_type": "Flash Flood", "admin1": "NE", "admin2": "Saline",
 "begin": "2019-03-14T18:00:00Z", "end": "2019-03-15T02:00:00Z",
 "deaths": 2, "injuries": 0, "damage_property": 1500000,
 "lat": 40.28, "lon": -96.96, "raw": {}}

// articles.jsonl
{"doc_id": "...", "lang": "es-US", "published": "2019-03-16",
 "outlet": "...", "url": "...", "text": "..."}

// links.jsonl
{"doc_id": "...", "record_id": "noaa:ep_60904", "confidence": 0.91,
 "method": "blocking+llm_verify", "model": "...", "prompt_version": "v3",
 "evidence_sentence": "...", "verified_by": "model|human"}

// training.jsonl — one row per linked pair
{"doc_id": "...", "record_id": "...", "lang": "es-US", "pub_lag_days": 2,
 "spans": [{"field": "deaths", "role": "target", "start": 412, "end": 413,
            "text": "2", "match": "exact", "qualifier": "exact",
            "admin_level": "admin2"},
           {"field": "damage_direct", "role": "target", "start": 630, "end": 640,
            "text": "5 millones", "match": "normalised", "qualifier": "approx",
            "currency_start": 641, "currency_end": 645}],
 "categorical": {"event_type": "flash_flood", "status": "confirmed"},
 "unmatched_fields": ["damage_property"],
 "unavailable_fields": ["houses_destroyed"]}
```

Keep `match`, `qualifier`, `unmatched_fields` and `unavailable_fields` in the file — they
drive the mask-vs-negative decision and they are the bucket measurement.

## Conventions

- All dates ISO 8601, UTC, explicit offset in source data preserved under `raw`.
- **Language codes are BCP-47**, stored canonically; derive ISO 639-3 for the training
  loader rather than the reverse. BCP-47 subsumes the bare language code and adds script
  and region subtags, which the sources actually require: DesInventar's Americas installs
  span many regional Spanish and Portuguese varieties, and script subtags matter wherever a
  language is written in more than one. Collapsing to a bare code is irreversible. BCP-47
  is also what Data Statements require (Stage 8).
- Every stage writes its output; no stage regenerates a prior stage's output implicitly.
- Every derived artefact records the code version and source snapshot date.
- Implementation in Julia: `CSV.jl`, `DataFrames.jl`, `JSON3.jl`, `HTTP.jl`, stdlib `Dates`
  and `Unicode`. Stage 4 via `PromptingTools.jl` or plain `HTTP.jl` + `JSON3`.
- **Offsets are 0-based, half-open, in Unicode codepoints, over NFC-normalised text.**
  Julia indexes `String` by UTF-8 byte; Python indexes `str` by codepoint, and HuggingFace
  `return_offsets_mapping=True` returns codepoint offsets. Storing Julia byte offsets and
  consuming them in Python silently corrupts every span in every article containing a
  non-ASCII character — biased toward exactly the multilingual signal this project exists
  to capture. Normalise with `Unicode.normalize(s, :NFC)` on ingest; convert at the Julia
  boundary, not at the consumer.
- Any stage emitting spans validates `text[start:end] == span.text` on a sample, in both
  Julia and Python, before its output counts as done.

## Out of scope for this repo

Model training, evaluation harness, inference serving. Deliverable is the dataset plus
the bucket analysis report that determines the architecture.

**EM-DAT and other catastrophe-threshold disaster databases are deliberately excluded.**
Not merely out of scope — the threshold design is wrong for damage assessment. An event
enters EM-DAT on any one of: ten or more deaths, a hundred or more affected, a declared
state of emergency, or a call for international assistance. Those cutoffs are arbitrary
with respect to damage — a nine-death event is not categorically different from a ten-death
one — and half the criteria measure governmental and diplomatic response rather than
physical impact, so inclusion tracks state capacity and political salience as much as it
tracks damage. The resulting dataset is a censored sample with a selection mechanism that
correlates with the very thing being measured.

This project needs continuous damage records across the full severity range, which is what
NOAA Storm Events provides and what DesInventar's no-threshold design preserves. A model
trained on continuous records can estimate anywhere on that range; one trained on a
threshold-censored sample learns the threshold. Do not reintroduce such a database as a
"coverage" source.
