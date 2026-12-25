# Evidence-Preserving Extraction with LLMs. Methods and Evaluation for Knowledge Synthesis

Methodological research on information extraction and knowledge synthesis with
LLMs: source fidelity, unsupported additions, omissions, uncertainty and cost as
extraction moves from mentions and quantities to context and reported causal claims.
Extreme-weather damage in English news is the first case study, with NOAA Storm
Events as an imperfect external benchmark.

## Source data

The repository contains metadata and retrieval code, not source datasets.

- [Data summary, coverage and research-use permissions](data/README.md)
- [Acquisition manifests](data/manifests) and [source registry](data/sources.toml)

## Julia tools

`src/` provides local-model transport, Gemma/Qwen token counters and source
retrieval functions. `scripts/` contains acquisition and verification commands.
Serving recipes are in `config/models/`.
The [pilot guide](scripts/analysis.md#pilot-preparation-and-execution)
describes the separate sampling, extraction and analysis commands.

```bash
mkdir -p data/raw data/local/tmp data/local/julia-depot
export TMPDIR="$PWD/data/local/tmp"
export JULIA_DEPOT_PATH="$PWD/data/local/julia-depot"
julia --project=. -e 'using Pkg; Pkg.instantiate()' > data/local/setup.log 2>&1
julia scripts/retrieve_data.jl verify all data/raw data/local/source-check.toml > data/local/source-check.log 2>&1
```

The [results analysis](scripts/analysis.md) checks quotations with Jacquard,
scores mentions and linked claims against independent references, and compares
accuracy, coverage and cost on paired articles. NOAA agreement is reported
separately. Prepare the pinned Jacquard environment before running the checks.

```bash
julia --project=environments/jacquard -e 'using Pkg; Pkg.instantiate()' > data/local/jacquard-setup.log 2>&1
```

Software unit checks use synthetic inputs and do not run models or acquire data:

```bash
julia --project=. test/runtests.jl > data/local/tests.log 2>&1
```

## Licensing and citation

Software and documentation use [Apache-2.0](LICENSE). Data and model assets retain
their source-specific terms; see [the data inventory](data/README.md).

Cite the exact commit or archived release and the underlying data/software sources;
[CITATION.cff](CITATION.cff) provides metadata.
