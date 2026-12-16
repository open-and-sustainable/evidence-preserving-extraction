# AGENTS.md — Evidence-Preserving Extraction

## Scope and agreement

Study how LLM information extraction preserves source claims as requests become
more complex: mentions, observations, context and reported causal attributions.
Compare fidelity, coverage, uncertainty and cost. Extreme-weather damage in English
news, with NOAA Storm Events as an external benchmark, is the first case study.

Agree on research questions and hypotheses before preparing the registration,
ScienceLogo workflow or new experiments. Existing runs are exploratory development
evidence. The manuscript's proposed strategy is a draft, not an agreed or registered
workflow. Do not generate ScienceLogo pages until the design is agreed.

## Working rules

- Implement the research software in Julia. Do not introduce Python code,
  PythonCall bridges or managed Python environments. Preserve accurate historical
  manifests even when they record earlier dependencies.
- Preserve local-model runners, configurations and completed-run provenance.
  Cleanup does not authorize inference, service startup or model downloads.
- Keep user-facing replies and progress updates to three lines or fewer.
- Do not compile the article locally. The ignored `article/` directory has its
  own Overleaf Git repository; commit and push article edits there automatically.
- Keep article typography black. Retain the agreed font, layout, table rules,
  abstract/keyword placeholders and running header unless asked to change them.
- Keep batch commands quiet and write logs to files. Use foreground commands
  suitable for tmux; do not introduce nohup or background execution without a request.
- Do not change repository visibility, register a study or publish data without
  authorization. Preparing a public release does not authorize those actions.

## Protocol and experiments

Use **Extraction protocol** for instructions, definitions, schema, examples and
evidence/missing-value rules. Use **Source text** for the complete article or report.
Each article starts a fresh request with no conversation history.

Version the prompt, schema, model identities, decoding/context settings, sampling,
thresholds and comparison rules in configuration files. Store exact requests,
responses, failures, checksums and runtime records. Do not overwrite completed
experiments or modify frozen snapshots.

Whole-document prompted extraction is the baseline. Diagnose errors before choosing
prompt revision, another model, constraints, retrieval, ensembles or fine-tuning.
These are candidate comparisons, not components to build by default. Hold cases and
field definitions fixed within comparisons; test combinations explicitly. Numerical
acceptance criteria and final model selection remain open.

Distinguish requested complexity from document difficulty. Assess fields,
relationships and complete claims. When adding fields, also compare fields common
to both conditions. Measure unsupported additions, wrong attachments, omissions,
lost qualifications, repeatability, failures, latency and resource use.

Retrieval must retain the original document and account for missed evidence.
Never supply benchmark answers or evaluation labels as extraction input or examples.
Ensemble agreement is not ground truth: preserve member outputs, minority claims and
disagreements. Do not average conflicting counts or sum overlapping claims.

## Evidence and the weather-impact case study

Extract what the source asserts, preserving its biases, uncertainties, speakers,
conflicting accounts and omissions. A reported attribution does not establish the
actual cause. Co-occurrence does not establish a causal claim in the source.

Check occurrence, amount, attribution and event identification separately. Targets
are direct deaths, direct injuries and physical damage to assets or crops. An
attributable impact may have an unknown amount. Keep service disruption, foregone
activity, prevented damage, relief payments, response expenditure and unallocated
mixed totals outside direct-damage values. Historical `loss_indirect` outputs retain
the meanings of their original protocols.

Every non-null value or relationship needs supporting passages. Quote presence
alone does not establish semantic support. Explicit zero is a measurement; silence
is missing information. Preserve written place, date, units, bounds, scope and
valuation basis. Administrative resolution and normalization occur downstream.
An article may yield zero or more separately supported impact records.

Verify saved extractions with the versioned Jacquard protocol before new comparisons.
The Julia verifier reads the exact request and response and records schema, quote
and field findings. Apply identical rules to all arms. Retain incomplete responses,
missing fields and unresolved findings. Use `environments/jacquard/` and
`config/jacquard-verification-v1.toml`.

NOAA is an imperfect, human-produced benchmark. Compare only compatible impact
definitions, event identities, geographic/asset scopes and reporting cutoffs. An
early article count may legitimately differ from a later record. Shared news sources
are not independent corroboration. Absence from NOAA does not prove a false positive.
No new hand-annotated gold corpus is planned; disagreements require documentary
evidence and explicit rules.

Use episode IDs when linking reports to comparable county/zone rows. Do not treat
regional claims as county values or sum overlapping reference rows. Compare direct
casualties to direct reference components where supported. Retain unresolved links
and incompatible scopes instead of forcing numeric scores.

Keep damage and hazard independent. Do not supply Copernicus, EFAS, EFFIS, ERA5,
reanalysis or other external hazard data to extraction or candidate selection.
Physical characterization comes from the source. Event assembly, hazard joins and
downstream impact estimation remain outside this case study.

Maintain size neutrality across relevance filters, context limits, confidence,
retrieval and matching. Audit each selection step by reference magnitude decile;
keep zeros, missing magnitudes and unquantified impacts separate. Report by field,
model, cohort, hazard and region; separate languages if later added.

Additional damage sources must provide quantitative impacts, subnational geographic
identifiers, place-period overlap with obtainable whole news documents, and coverage
without a severity threshold. Verify document structure and access conditions;
familiarity or convenience alone does not qualify a source.

## Files and release

- `config/`, `schemas/`, `src/`, `scripts/` and `test/` hold the implementation;
  `sources/` records acquisitions and run provenance.
- Large data, model artifacts and raw outputs stay outside Git. Preserve URLs,
  revisions, dates, sizes and SHA-256 checksums in source manifests.
- Omit all source datasets from the software release. Track only metadata and
  retrieval instructions in `data/`; keep the candidate catalogue separate from
  acquired and selected corpora. Do not interpret a catalogue entry as approval
  of a new evaluation workflow or an unlimited bulk download.
- Preserve the existing data store and `WEATHER_EXTREMES_DATA` interface unless a
  migration is requested. Renaming the repository does not rename its data store.
- Separate third-party data rights from original code and results. Public access
  to news does not establish permission to redistribute its text. Do not publish
  full articles, copied passages or raw responses under our own license without
  verified rights.
- Historical local review notes are development evidence, not current instructions
  or preregistered decisions. Preserve useful findings; remove obsolete plans.
- Dates use ISO 8601; languages use BCP-47. Preserve raw source values.
