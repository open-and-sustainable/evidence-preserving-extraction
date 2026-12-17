# Data inputs and coverage

The target interval for news and NOAA comparisons is **2005–2025 inclusive**, recorded in [the source configuration](../config/sources.toml).

## Local holdings

| Input | Locally archived dates | Files | Verified bytes | Records in 2005–2025 |
|---|---|---:|---:|---:|
| [NOAA Storm Events](https://www.ncei.noaa.gov/access/storm-events-database/) | 1950–2026; latest year partial | 234 | 360,700,076 | Benchmark; annual CSVs for 2005–2025 are present |
| [CommonsWire v0.3.0](https://huggingface.co/datasets/obadakr/commonswire/tree/v0.3.0) | 2001–2026 snapshot | 14 | 721,020,431 | 291,703 article records from 62 sources |
| [Media Storms/NELA derivative](https://huggingface.co/datasets/Blablablab/mediaStorms) | Predominantly 2020–2021 | 2 | 6,129,557,727 | 4,567,322 full-text article records |

The NOAA copy contains 231 annual CSV archives and three format documents. The complete archival copy is retained; the comparison target is 2005–2025.

The [acquisition table](coverage/acquisition.csv) reports checksum-verified local files. The [CommonsWire source-year table](coverage/commonswire_source_year.csv) gives article counts and observed publication days; this multilingual, global corpus does not provide verified US state geography. The Media Storms/NELA tables give [outlet state and year](coverage/media_storms_outlet_state_year.csv) and [outlet state, city, source and year](coverage/media_storms_outlet_state_year_source.csv). Of its in-period full-text records, 1,356,927 have an outlet state, covering 46 states, 26,757 distinct state-days and 121,839 distinct outlet city-days. Missing outlet geography is marked `unknown`. These are **outlet locations**, not locations of damage events in articles. The complete [counts and definitions](coverage/downloaded_news.toml) are machine-readable. The corpus name “Media Storms” refers to concentrated media attention, not weather storms; the full file is general news.

CommonsWire carries an open licence and required credit line per article; see its [licence file](https://huggingface.co/datasets/obadakr/commonswire/blob/v0.3.0/LICENSES.md). The Media Storms/NELA file is a [public research release](https://huggingface.co/datasets/Blablablab/mediaStorms); underlying news articles remain copyrighted by their publishers. Raw text is for local analysis and is not committed or redistributed here. Raw inputs belong in `data/raw/`; caches and temporary files belong in `data/local/`. Both directories are ignored by Git.

## Government reporting requirements and changes

- **3 August 1993:** [Public Law 103-62, the Government Performance and Results Act](https://www.govinfo.gov/content/pkg/STATUTE-107/pdf/STATUTE-107-Pg285.pdf), established a federal performance-measurement framework, with phased implementation. [NWS policy 10-16, section 4, dated 1 May 2014](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016c.pdf#page=3), explicitly connects performance verification and validation to that Act. This is a program-performance requirement, rather than independent certification of every Storm Events damage claim.
- **1 July 1994:** The Storm Data manual revision introduced Paradox-based preparation, editing and upload. Its implementation date is documented in the [contemporary NWS newsletter](https://www.weather.gov/media/publications/Aware/94spring-aware.PDF#page=24).
- **6 January 2003:** [NWS Instruction 10-1605](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016005a.pdf#page=1) superseded the 1994 manual. Section 2 describes documentation and verification responsibilities; section 4 requires electronic monthly submissions within 60 days, including reports for months without events.
- **26 August 2004:** The [revised instruction](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016005c.pdf#page=1) explicitly changed direct and indirect death definitions. Its disclaimer also states that some external-source information may remain unverified.

[NOAA's database history](https://www.ncei.noaa.gov/access/storm-events-database/database-details) dates comprehensive event-type coverage to 1996. Its [FAQ](https://www.ncei.noaa.gov/access/storm-events-database/faq) describes the October 2006 database transition and October 2007 map-based location entry. Coverage, storage precision and reporting requirements are distinct from demonstrated accuracy. The 2005–2025 target does not presume that subsequent recording rules remained unchanged.

## Retrieval and verification

The [registry](sources.toml) and [manifests](manifests) record source URLs, revisions, sizes and SHA-256 checksums. `scripts/download_news.jl` retrieves the enabled news sources with resumable transfers. `scripts/news_status.jl` checks their local SHA-256 hashes and refreshes the acquisition table. `scripts/summarize_downloaded_news.jl` regenerates the coverage tables from dated article records. All three scripts write only within this repository.
