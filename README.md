# Evidence-Preserving Extraction with LLMs. Methods and Evaluation for Knowledge Synthesis

Methodological research on information extraction and knowledge synthesis with
LLMs: source fidelity, unsupported additions, omissions, uncertainty and cost as
extraction moves from mentions and quantities to context and reported causal claims.
Extreme-weather damage in English news is the first case study, with NOAA Storm
Events as an imperfect external benchmark.

## Source data

The repository contains metadata and retrieval code, not source datasets.

- [Source holdings and rights](DATA.md)
- [NOAA and news retrieval instructions](data/README.md)
- [Acquisition manifests](data/manifests) and [source registry](data/sources.toml)
- [Historical US news-corpus map](docs/news-corpora.md) and [source/access catalogue](data/corpora.toml)

## Julia tools

`src/` provides local-model transport, Gemma/Qwen token counters and source
retrieval functions. `scripts/` contains acquisition and verification commands.
Serving recipes are in `config/models/`.

```bash
julia --project=. -e 'using Pkg; Pkg.instantiate()' > setup.log 2>&1
export WEATHER_EXTREMES_DATA=/path/to/external/data
julia scripts/retrieve_data.jl verify all "$WEATHER_EXTREMES_DATA" /tmp/source-check.toml > source-check.log 2>&1
```

The separate `environments/jacquard/` environment pins Jacquard for source-evidence
checks.

Software unit checks use synthetic inputs and do not run models or acquire data:

```bash
julia --project=. test/runtests.jl > tests.log 2>&1
```

## Licensing and citation

Software and documentation use [Apache-2.0](LICENSE). Data and model assets retain
their source-specific terms; see [DATA.md](DATA.md).

Cite the exact commit or archived release and the underlying data/software sources;
[CITATION.cff](CITATION.cff) provides metadata.
