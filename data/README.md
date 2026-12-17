# Data inputs and coverage

News acquisition includes **every annual file** available from the two pinned source releases. The year ranges below describe archive labels; the manifests list every available year, including gaps.

| Input | Full source period | Files | Download size | Research-use terms |
|---|---|---:|---:|---|
| American Stories | 1770–1964; 180 available years | 180 | 340.38 GB | [CC BY 4.0](https://huggingface.co/datasets/dell-research-harvard/AmericanStories#licensing-information) |
| Newswire | 1878–1977; all 100 years | 100 | 35.14 GB | [CC BY 4.0](https://huggingface.co/datasets/dell-research-harvard/newswire#licensing-information) |
| NOAA Storm Events | 1950–2026; latest year partial | 234 | 0.36 GB | [US federal public-domain data](https://www.ncei.noaa.gov/access/storm-events-database/) |

American Stories uses public-domain Chronicling America scans. Newswire describes its source wire articles as public domain. Credit both corpus authors under their linked dataset licences. [Excluded inputs](excluded.csv) record sources without a verified research-use basis or the required article structure.

## Acquisition and measured coverage

The full news download is in progress. [Acquisition counts](coverage/acquisition.csv) report the latest saved verification snapshot; live progress is in `data/local/news-download.toml`. Both source revisions, download URLs, year labels, byte sizes and SHA-256 checksums are recorded in the [manifests](manifests) and [source registry](sources.toml).

After acquisition, the Julia summarizer reads every annual file and produces article/text totals, publication dates, newspaper/source inventories, state/year and city/year tables, and distinct observed newspaper-days, state-days and city-days. Exact text hashes identify identical transcriptions; they do not establish the number of independent stories.

Geography denotes the newspaper's publication location. Newswire provides separate lists of publication dates and newspapers, so joint place/day counts require a source that preserves those pairings. NOAA includes 231 annual CSV archives and three format documents; event-type coverage changes over time.

## Storage and commands

Raw files are in `data/raw/`; temporary files, progress reports and logs are in `data/local/`. Both directories are ignored by Git. The public repository contains metadata, retrieval code and aggregate tables.

Run from the repository root after the Julia setup in the main README:

```bash
export TMPDIR="$PWD/data/local/tmp"
export JULIA_DEPOT_PATH="$PWD/data/local/julia-depot"
julia scripts/download_news.jl 4 > data/local/news-download.log 2>&1
julia scripts/news_status.jl
julia --project=. scripts/summarize_data.jl data/raw > data/local/coverage.log 2>&1
```

The downloader resumes partial transfers, preserves verified annual files and verifies each completed file against its provider checksum. `scripts/catalog_news.jl` regenerates the full inventories from the revisions in `config/sources.toml`.
