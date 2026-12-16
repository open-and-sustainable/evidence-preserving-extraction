# Evidence-Preserving Extraction

Methodological research on information extraction and knowledge synthesis with
LLMs: source fidelity, unsupported additions, omissions, uncertainty and cost as
extraction moves from mentions and quantities to context and reported causal claims.
Extreme-weather damage in English news is the first case study, with NOAA Storm
Events as an imperfect external benchmark.

Research questions, hypotheses and registration precede agreement on the study
workflow. No extraction performance or registered evaluation is claimed here.

## Source data

The repository contains metadata and retrieval code, not source datasets.

- [Source holdings and rights](DATA.md)
- [NOAA and news retrieval instructions](data/README.md)
- [Acquisition manifests](data/manifests) and [source registry](data/sources.toml)
- [Broader US news-corpus assessment](docs/news-corpora.md) and [candidate catalogue](data/corpora.toml)

LA Times is one geographically uneven outlet. Its holdings cannot stand in for
national newspaper coverage or justify comparison with all nationwide NOAA records.

## Julia tools

`src/` retains reusable local-model transport, Gemma/Qwen token counters and source
retrieval functions. `scripts/` contains acquisition and verification commands.
Serving recipes are in `config/models/`. The application code requires no Python.

```bash
julia --project=. -e 'using Pkg; Pkg.instantiate()' > setup.log 2>&1
export WEATHER_EXTREMES_DATA=/path/to/external/data
julia scripts/retrieve_data.jl verify all "$WEATHER_EXTREMES_DATA" /tmp/source-check.toml > source-check.log 2>&1
```

The separate `environments/jacquard/` environment pins Jacquard for source-evidence
checks. Literal quote and schema checks alone cannot establish contextual support,
correct causal attribution or extraction completeness. Study protocols remain open.

Software unit checks use synthetic inputs and do not run models or acquire data:

```bash
julia --project=. test/runtests.jl > tests.log 2>&1
```

The manuscript has its own repository. Data, model weights and raw responses stay
outside Git. No model service or experiment is started by setup or source inventory.

## Licensing and citation

Original software and documentation use [Apache-2.0](LICENSE); original research
results use [CC BY 4.0](LICENSE-RESULTS.md), subject to third-party exclusions.
Neither grants rights to news, model assets or other source material. See [DATA.md](DATA.md).

Cite the exact commit or archived release and the underlying data/software sources;
[CITATION.cff](CITATION.cff) provides metadata. No Zenodo DOI or registration is claimed.
