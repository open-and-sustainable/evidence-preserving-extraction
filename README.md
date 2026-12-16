# Evidence-Preserving Extraction

Research software for assessing how faithfully LLMs extract information from text
as requests progress from identifying mentions to recovering observations, context
and reported causal attributions. The methodological questions concern fidelity,
coverage, uncertainty and cost.

The first case study uses English news about extreme-weather damage and NOAA
Storm Events as an external benchmark. The repository contains the existing Julia
code for local-model extraction, source preparation, verification and comparison.

**Status:** exploratory development. Research questions and hypotheses will be
agreed before preregistration and a new evaluation. The proposed study workflow
has not yet been agreed. ScienceLogo documentation and generated pages will follow
that agreement. Existing scripts and configurations describe implemented development
tools, not a registered confirmatory protocol.

## What is included

| Directory | Contents |
|---|---|
| `src/` | Julia extraction contracts, token counters, date/place handling, evidence checks and reference comparison |
| `scripts/` | Existing acquisition, preparation, local-model, verification and reporting entry points |
| `config/` | Versioned prompts, model settings, sampling and comparison policies, including frozen snapshots |
| `schemas/` | Structured extraction schemas |
| `sources/` | Source URLs, revisions, checksums, acquisition manifests and development-run provenance |
| `data/` | Metadata-only source registry, retrieval guide and candidate corpus catalogue |
| `environments/jacquard/` | Separate pinned Julia environment for Jacquard verification |
| `test/` | Julia tests and synthetic fixtures |

All source datasets, model artifacts and raw responses remain outside Git. The article
is maintained in its own repository and is excluded here.

## Existing local data

The data store is still `/home/riccardo/data/weather-extremes-corpus`; renaming
the Git repository did not move it. Set `WEATHER_EXTREMES_DATA` to the location
of your own data store.

| Material | Existing local copy | Redistribution status |
|---|---|---|
| NOAA Storm Events | Nationwide details, fatalities and locations for 1950–2026: 231 annual CSV archives plus supporting files, about 361 MB; California 1996–2018 subset also present | NOAA public-domain data can be archived with source attribution and applicable notices |
| LA Times | Eight Parquet shards, about 4.90 GB; the source audit records 2,229,902 articles, including 1,975,536 in 1996–2018 | No redistribution permission verified; raw text and text-bearing outputs are excluded from the software release |
| Geography and tokenizers | Pinned supporting files for matching and native Julia token counting | Third-party terms apply; acquisition records are included |
| Development artifacts | Saved local requests, responses, comparisons and checks | Text-bearing artifacts require source-rights review before release |

LA Times is the only downloaded newspaper corpus. ALNC and other newspaper
alternatives were assessed but not acquired as usable corpora. Small official-report
access probes are documented separately. See [DATA.md](DATA.md) for exact paths,
counts, source manifests and reuse conditions.
The [retrieval guide](data/README.md) gives commands for NOAA and LA Times, exact
snapshot checks and fresh acquisitions. The [corpus survey](docs/corpus-survey.md)
records additional candidates and their access and coverage limitations.
The [2026-12-16 file inventory](sources/local-data-inventory-2026-12-16.toml)
verified all 245 source files against their recorded sizes and SHA-256 hashes.

## Julia setup

The research implementation is Julia-only. The previous managed Python environment
and bridges have been removed; historical manifests remain accurate records of
earlier software. Use Julia 1.13 for the recorded environments.

```bash
export WEATHER_EXTREMES_DATA=/home/riccardo/data/weather-extremes-corpus
julia --project=. -e 'using Pkg; Pkg.instantiate()' > setup.log 2>&1
julia --project=environments/jacquard -e 'using Pkg; Pkg.instantiate()' > jacquard-setup.log 2>&1
```

The second environment pins Jacquard to a specific Git commit. Package versions
and previous environment snapshots are retained for reproducibility.

To inspect the local source copies without contacting a model or source server:

```bash
julia scripts/retrieve_data.jl verify all "$WEATHER_EXTREMES_DATA" /tmp/source-verification.toml > inventory.log 2>&1
```

The output path must be new. Verification compares stored files with acquisition
manifests; it does not parse news articles or open reserved evaluation inputs.
Use `plan` instead of `verify` for a size-only availability check, or `fetch` to
explicitly retrieve missing pinned files under the applicable source conditions.

## Existing local-model tooling

The implemented configurations use Ollama's local OpenAI-compatible endpoint,
with pinned Gemma and Qwen model aliases and digests. One complete article is
submitted per fresh request. Context size, output reservation, thinking settings,
seed, decoding settings and failure handling are explicit in configuration files.

| Entry point | Purpose |
|---|---|
| `scripts/fetch_local_model.jl` | Download a model selected by an explicit configuration |
| `scripts/test_local_setup.jl` | Synthetic deployment and context checks |
| `scripts/check_gemma_token_counter.jl`, `scripts/check_qwen_token_counter.jl` | Check Julia token counts against recorded native counts |
| `scripts/run_direct_impact.jl` | Sample, prepare and run the implemented direct-impact development experiment |
| `scripts/verify_extractions.jl` | Apply Jacquard to saved extractions |
| `scripts/report_scoped_comparison.jl` | Compare evidence-supported claims with compatible NOAA references |

The implemented direct-impact configuration is
[`config/direct-impact-v1.toml`](config/direct-impact-v1.toml), with its
[Extraction protocol](config/direct-impact-v1/extraction-protocol.txt) and
[schema](schemas/direct-impact-v1.schema.json). Existing model/runtime pins are in
[`config/evaluation-protocol-v1.toml`](config/evaluation-protocol-v1.toml).
Recorded GPU/context settings are requirements of those development configurations,
not a claim that every deployment needs the same hardware.

For an explicitly chosen new development run, with its configured local model
already available, the existing commands are:

```bash
run_dir="$WEATHER_EXTREMES_DATA/experiments/my-new-gemma-run"
julia --project=environments/jacquard scripts/run_direct_impact.jl prepare "$WEATHER_EXTREMES_DATA" "$run_dir" gemma > prepare.log 2>&1
julia --project=environments/jacquard scripts/run_direct_impact.jl infer "$WEATHER_EXTREMES_DATA" "$run_dir" gemma > infer.log 2>&1
```

Use `qwen` with a separate new output directory for the other configured model.
`infer` makes local model calls; setup and inventory commands do not. Keep these
commands in the foreground, including when using tmux. Do not overwrite completed
runs or treat a development configuration as the future preregistered study.

## Verification and interpretation

Preserve what the source reports, including qualifications and missing information.
The case study targets direct deaths, direct injuries and physical damage to assets
or crops. An attributable impact may have an unknown amount; an explicit zero is
different from no information. A causal link needs source evidence, beyond proximity
of an impact and a weather term.

Saved responses are verified against their exact Source text with Jacquard before
comparison. Literal quote and schema checks do not establish semantic support by
themselves. NOAA agreement is meaningful only when event identity, impact definition,
place, asset scope and reporting time align. NOAA reporting can be biased or wrong,
and can share news sources with the extractor. Unmatched claims remain unresolved
until the source and comparison evidence establish their status.

Report unsupported additions, omissions, wrong relationships and lost qualifications
alongside conditional benchmark agreement. Preserve small impacts and audit filters
by magnitude. No hazard/reanalysis data are supplied as extraction input.

## Tests and historical records

```bash
julia --project=. test/runtests.jl > tests.log 2>&1
```

The tests use synthetic fixtures and saved configuration contracts; they do not
start an LLM service. The existing development comparisons and model checks remain
exploratory. [Software history](docs/software-history.md) explains the Julia-only
transition and the retired external-library date policy. Frozen snapshots and
completed-run manifests retain their original versions and meanings.

## Licensing and citation

Original software and project documentation are licensed under
[Apache-2.0](LICENSE). Original project-authored research results use
[CC BY 4.0](LICENSE-RESULTS.md), subject to the explicit third-party exclusions.
Neither license grants rights to LA Times articles, model assets or other source
material. NOAA public-domain observations remain public domain. See [DATA.md](DATA.md).

Public release and a versioned Zenodo replication archive are planned. No DOI or
preregistration is claimed yet. Cite the specific commit or archived release used,
the underlying datasets and the relevant model/software sources.
