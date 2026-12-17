# Data inputs and coverage

Raw inputs are stored in `data/raw/`. Local caches and logs are in `data/local/`. Both directories are ignored by Git. Published files contain source references, checksums and aggregate counts.

## Research-use permissions

| Input | Basis for research use | Source |
|---|---|---|
| NOAA Storm Events | US federal public-domain data | [NCEI](https://www.ncei.noaa.gov/access/storm-events-database/) |
| American Stories | CC BY 4.0 dataset licence | [Dataset terms](https://huggingface.co/datasets/dell-research-harvard/AmericanStories#licensing-information) |
| Newswire | CC BY 4.0 dataset licence | [Dataset terms](https://huggingface.co/datasets/dell-research-harvard/newswire#licensing-information) |

American Stories uses public-domain newspaper scans from Chronicling America; Newswire describes its source wire articles as public domain. Credit the corpus authors under their linked CC BY 4.0 terms. [Excluded inputs](excluded.csv) have no verified research-use basis for the acquired copy or lack the required article structure.

## Measured local news coverage

The downloaded news inputs cover **1950**. Counts below use every record in the retained files.

| Corpus | Article/text records | Newspaper IDs | Publication dates | Observed days | State-days | City-days |
|---|---:|---:|---|---:|---:|---:|
| American Stories | 745,085 | 66 | 1950-01-01–1950-12-31 | 364 | 2,225 | 3,473 |
| Newswire | 42,089 | 675 | 1950-01-01–1950-12-31 | 365 | — | — |

**Totals:** 787,174 nonempty article/text records; 778,770 distinct exact texts; 739 newspaper identifiers; 365 distinct publication dates. Known paired coverage contains 4,054 newspaper-days, 2,225 state-days and 3,473 city-days.

American Stories counts associated article units supplied by the corpus; Newswire counts wire-story records. Distinct exact texts use SHA-256 of the unchanged text. Differently transcribed or rewritten copies remain distinct, so their total does not establish the number of independent stories.

A **source-day** is one newspaper identifier and publication date with retained text. A **state-day** or **city-day** is one publication place and date with retained text, counted once across newspapers. Places come from bibliographic metadata. Newswire supplies separate outlet and date lists, so its joint place/day counts remain blank.

## Paired state coverage

| State | Year | Article records | Newspaper IDs | Observed publication days |
|---|---:|---:|---:|---:|
| Unresolved | 1950 | 7,943 | 2 | 282 |
| AK | 1950 | 78,849 | 10 | 308 |
| AR | 1950 | 7,024 | 1 | 52 |
| AZ | 1950 | 8,399 | 3 | 61 |
| DC | 1950 | 333,460 | 1 | 363 |
| DE | 1950 | 27,076 | 2 | 103 |
| FL | 1950 | 23,845 | 3 | 172 |
| IL | 1950 | 2,612 | 2 | 41 |
| MA | 1950 | 4,990 | 1 | 52 |
| MD | 1950 | 31,901 | 4 | 94 |
| MI | 1950 | 9,255 | 1 | 49 |
| MN | 1950 | 12,330 | 2 | 52 |
| MS | 1950 | 24,758 | 6 | 141 |
| MT | 1950 | 33,575 | 7 | 168 |
| NC | 1950 | 9,075 | 3 | 94 |
| OH | 1950 | 112,711 | 12 | 293 |
| VA | 1950 | 2,729 | 1 | 42 |
| WA | 1950 | 14,553 | 5 | 140 |

American Stories has 7,943 records with unresolved state and 17,792 with unresolved city. These remain in text totals.

## Tables and retrieval

- [Per-corpus totals](coverage/corpora.csv) and [combined totals](coverage/totals.toml)
- [Newspaper/source inventory](coverage/sources.csv)
- [State/year coverage](coverage/states.csv)
- [City/year coverage](coverage/cities.csv)
- [Active source registry](sources.toml) and [acquisition manifests](manifests)

The NOAA copy contains 234 files: 231 annual CSV archives for 1950–2026 and three format documents; the latest year is partial. Its event-type coverage changes over time.

Run from the repository root. All outputs stay inside this directory tree.

```bash
mkdir -p data/raw data/local/tmp data/local/julia-depot
export TMPDIR="$PWD/data/local/tmp"
export JULIA_DEPOT_PATH="$PWD/data/local/julia-depot"
julia scripts/retrieve_data.jl fetch all data/raw data/local/fetch.toml > data/local/fetch.log 2>&1
julia --project=. scripts/summarize_data.jl data/raw > data/local/coverage.log 2>&1
```

Use a new retrieval-report filename for each invocation.
