# Data organization and retrieval

This directory contains metadata only. `sources.toml` identifies acquired
collections, `manifests/` holds acquisition records, and `corpora.toml` lists
additional candidate news sources. Source datasets remain outside Git.

The relative external layout is:

```text
$WEATHER_EXTREMES_DATA/
  noaa-storm-events/2026-11-01/raw/   nationwide annual CSV.gz files
  noaa-storm-events/2026-11-01/       source format documents and listing
  news/latimes/2026-11-01/raw/        eight original Parquet shards
  news/latimes/2026-11-01/            pinned source card and file listing
  gazetteer/                         supporting geography
  models/                            tokenizer assets; serving runtime owns weights
  runs/                              local requests, responses and verification
```

The current local store is `/home/riccardo/data/weather-extremes-corpus`; its
source files have not been moved. On another machine, retain the relative layout
under an external directory of your choice.

## Inspect or verify existing files

The retrieval script uses Julia standard libraries. `plan` checks existence and
size; `verify` also checks SHA-256. Neither accesses the network, interprets article
bodies or contacts a model.

```bash
export WEATHER_EXTREMES_DATA=/path/to/external/data
julia scripts/retrieve_data.jl plan all "$WEATHER_EXTREMES_DATA" /tmp/data-plan.toml > data-plan.log 2>&1
julia scripts/retrieve_data.jl verify all "$WEATHER_EXTREMES_DATA" /tmp/data-check.toml > data-check.log 2>&1
```

Use a new report path for each invocation. `noaa` and `latimes` select individual
collections; `all` selects both. A plan can succeed with missing files, while
successful verification requires every file to match its manifest.

## Retrieve pinned source files

`fetch` explicitly downloads missing files from the recorded URLs. Byte size and
SHA-256 must match before installation. Matching existing files are kept; changed
existing files prevent acquisition and are never overwritten.

```bash
julia scripts/retrieve_data.jl fetch noaa "$WEATHER_EXTREMES_DATA" /tmp/noaa-fetch.toml > noaa-fetch.log 2>&1
julia scripts/retrieve_data.jl fetch latimes "$WEATHER_EXTREMES_DATA" /tmp/news-fetch.toml > news-fetch.log 2>&1
```

The LA Times revision is `67b0901083f16a8b74d5f9640b32cb8742febe2c`.
Applicable access rights remain the user's responsibility; see [DATA.md](../DATA.md).

An upstream historic file may be unavailable or changed, especially mutable NOAA
listings and supporting documents. The script reports this instead of relabelling
a current file as the old snapshot. Exact restoration requires a retained copy
when the original URL no longer supplies matching bytes. Derived local subsets
are separate from the raw acquisition manifests.

## Acquire a fresh snapshot

```bash
julia --project=. scripts/fetch_storm_events.jl "$WEATHER_EXTREMES_DATA" YYYY-MM-DD 1950 2026 > noaa-download.log 2>&1
julia --project=. scripts/fetch_latimes.jl "$WEATHER_EXTREMES_DATA" YYYY-MM-DD > news-download.log 2>&1
```

Replace the placeholder with the actual retrieval date. Existing manifests are
not overwritten. New manifests are written to `data/manifests/`; update the source
registry explicitly when adopting a different snapshot. NOAA follows the current
server listing. News acquisition follows the revision/shards in
[`config/sources.toml`](../config/sources.toml), including any boundary years.
The scripts also use the system `gzip` and `curl` utilities respectively.

Supporting acquisition manifests record geography and tokenizer assets separately.
Geography can inform downstream place resolution; it is not part of the model's
Source text. The [corpus assessment](../docs/news-corpora.md) identifies news
sources that could broaden geographic and temporal coverage before a study design
is selected.
