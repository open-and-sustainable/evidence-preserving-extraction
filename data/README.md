# Data organization and retrieval

This directory contains metadata only. `sources.toml` identifies acquired
collections and downloaded partitions, `manifests/` holds acquisition records,
and `corpora.toml` lists candidate news sources and their access checks. Source
datasets remain outside Git.

The relative external layout is:

```text
$WEATHER_EXTREMES_DATA/
  noaa-storm-events/2026-11-01/raw/   nationwide annual CSV.gz files
  noaa-storm-events/2026-11-01/       source format documents and listing
  news/latimes/2026-11-01/raw/        eight original Parquet shards
  news/latimes/2026-11-01/            pinned source card and file listing
  news/3dlnews2/2026-12-17/raw/       complete original 3DLNews2 ZIP
  news/newsroom/2026-12-17/raw/       complete development split
  news/newswire/2026-12-17/raw/       complete 1950 partition
  news/american_stories/2026-12-17/raw/ complete 1950 scan archive
  news/all_the_news/2026-12-17/raw/   one original Parquet shard
  news/ia_southwester/2026-12-17/raw/ 279 OCR text files and transport ZIP
  news/ia_agawam/2026-12-17/raw/      417 OCR text files and transport ZIP
  news/ia_issue_samples/2026-12-17/raw/ issue text and layout XML
  news/texas_sample/2026-12-17/raw/   one complete issue as IIIF/OCR JSON
  news/florida_sample/2026-12-17/raw/ one complete issue as PDF/text
  gazetteer/                         supporting geography
  models/                            tokenizer assets; serving runtime owns weights
```

Set `WEATHER_EXTREMES_DATA` to an external directory containing this layout.

## Inspect or verify existing files

The retrieval script uses Julia standard libraries. `plan` checks existence and
size; `verify` also checks SHA-256. Neither accesses the network, interprets article
bodies or contacts a model.

```bash
export WEATHER_EXTREMES_DATA=/path/to/external/data
julia scripts/retrieve_data.jl plan all "$WEATHER_EXTREMES_DATA" /tmp/data-plan.toml > data-plan.log 2>&1
julia scripts/retrieve_data.jl verify all "$WEATHER_EXTREMES_DATA" /tmp/data-check.toml > data-check.log 2>&1
```

Use a new report path for each invocation. Use a collection ID from
[`sources.toml`](sources.toml); `all` selects every registered collection or partition.
A plan can succeed with missing files, while
successful verification requires every file to match its manifest.

## Retrieve pinned source files

`fetch` explicitly downloads missing files from the recorded URLs. Byte size and
SHA-256 must match before installation. Matching existing files are kept; changed
existing files prevent acquisition and are never overwritten.

```bash
julia scripts/retrieve_data.jl fetch noaa "$WEATHER_EXTREMES_DATA" /tmp/noaa-fetch.toml > noaa-fetch.log 2>&1
julia scripts/retrieve_data.jl fetch latimes "$WEATHER_EXTREMES_DATA" /tmp/news-fetch.toml > news-fetch.log 2>&1
julia scripts/retrieve_data.jl fetch newsroom_dev "$WEATHER_EXTREMES_DATA" /tmp/newsroom-fetch.toml > newsroom-fetch.log 2>&1
julia scripts/retrieve_data.jl fetch ia_southwester_text "$WEATHER_EXTREMES_DATA" /tmp/southwester-fetch.toml > southwester-fetch.log 2>&1
julia scripts/retrieve_data.jl fetch 3dlnews2 "$WEATHER_EXTREMES_DATA" /tmp/3dlnews2-fetch.toml > 3dlnews2-fetch.log 2>&1
```

The LA Times revision is `67b0901083f16a8b74d5f9640b32cb8742febe2c`.
Applicable access rights remain the user's responsibility; see [DATA.md](../DATA.md).

The other acquired news IDs are `newswire_1950`, `american_stories_1950`,
`all_the_news_shard_00`, `ia_agawam_text`, `ia_issue_samples`,
`texas_dallas_voice_sample` and `florida_la_gaceta_sample`. Each selects exactly
the files in its acquisition manifest. For the two Internet Archive title bundles,
retrieval uses individual text-file URLs and checksums.

The 3DLNews2 manifest uses the collection's direct HTTPS archive URL. The archive
contains its original directory structure and compressed JSONL partitions; the
[format inventory](../docs/news-corpora.md#3dlnews2-text-and-date-checks) describes
the inspected fields and file-year labels.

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
The [corpus assessment](../docs/news-corpora.md) documents additional news sources
and their access routes.
