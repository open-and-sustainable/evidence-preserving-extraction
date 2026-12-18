# US news and NOAA Storm Events, 2005–2025

## News coverage by outlet location

The two collections contain **2,747,882 article records** from all 50 states and Washington, DC. They cover **267,961 of 391,170 possible state-days** (68.5%) and **1,049,272 city-days**. The latest publication date is **9 July 2025**. Media Storms/NELA accounts for most records in 2020 and 2021.

| Collection | Observed dates | Articles | States including DC | State-days | City-days |
|---|---|---:|---:|---:|---:|
| [3DLNews2](https://github.com/wm-newslab/3DLNews2) | 1 Jan 2005 – 9 Jul 2025 | 1,390,955 | 51 | 265,088 | 943,460 |
| [Media Storms/NELA](https://huggingface.co/datasets/Blablablab/mediaStorms) | 1 Apr 2020 – 31 Dec 2021 | 1,356,927 | 46 | 26,757 | 121,235 |
| **Combined** | **7,495 dates** | **2,747,882** | **51** | **267,961** | **1,049,272** |

Each cell shows the number of publication dates with at least one retained article from an outlet in that jurisdiction. A zero indicates a gap in the collections. Outlet geography alone cannot establish where a reported event occurred or whether a particular event received coverage.

![Publication days in each state and DC for each year from 2005 through 2025](coverage/state_year.svg)

- [State and year](coverage/state_year.csv) includes all 1,071 combinations and article counts by collection.
- [State, year, city and source](coverage/state_year_source.csv) lists each source label and media type with counts, observed days and date limits.
- [Annual totals](coverage/year.csv) and [collection totals and exclusions](coverage/downloaded_news.toml) count each date once per state or city across both collections. City counts group case-insensitive names within states, excluding 25,505 articles without a usable city. The 3,057 city labels may include spelling variants.
- The 6,208 source labels distinguish collection, state, city and outlet name. An outlet may appear under several names. The 2,401,544 distinct article bodies are counted by SHA-256 of the unchanged text. Syndicated reports can appear at several outlets.

## Selection rules

Both collections require a publication date within the [study interval](../config/sources.toml), nonempty text, an outlet name and a US state or DC. General reporting remains available for false-positive tests. The scripts apply no topic or language filter.

- **3DLNews2** uses the publication date inside the record, including records from earlier search years. It requires the source's news flag and rejects unsuccessful HTTP responses when a status is present. It excludes 20,576 records with a state different from the archive folder and 16,982 additional records sharing those outlet, city and state labels. This conservative rule may omit legitimate cross-border outlets.
- **Media Storms/NELA** uses the full article file. Of 4,567,468 records, 146 lacked text and 3,210,395 lacked a usable state.
- **Repeated captures** count once within each collection when state, city, outlet, date, URL, title and body match. This removed 160,636 captures. Revisions with different text remain separate.

[Acquisition checks](coverage/acquisition.csv) record verified archive sizes. The [registry](sources.toml) and [manifests](manifests) identify the releases and source terms. The 3DLNews2 software licence does not establish permission to use the article text. That permission remains unverified. Media Storms/NELA is a public research release with publisher copyrights retained. Only metadata and aggregate statistics are published here.

## NOAA Storm Events

The [NCEI snapshot](manifests/noaa-storm-events-2026-11-01.toml) covers all 21 years with 63 annual CSV archives and three format documents. [Annual row counts](coverage/noaa_year.csv) total **1,335,666 event details**, **18,920 fatality records** and **1,344,855 location records**. The three tables describe related records. All event types and reporting areas are retained.

## Government reporting requirements and changes

- **3 August 1993:** [Public Law 103-62, the Government Performance and Results Act](https://www.govinfo.gov/content/pkg/STATUTE-107/pdf/STATUTE-107-Pg285.pdf), established a federal performance-measurement framework, with phased implementation. [NWS policy 10-16, section 4, dated 1 May 2014](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016c.pdf#page=3), explicitly connects performance verification and validation to that Act. This is a program-performance requirement, rather than independent certification of every Storm Events damage claim.
- **1 July 1994:** The Storm Data manual revision introduced Paradox-based preparation, editing and upload. Its implementation date is documented in the [contemporary NWS newsletter](https://www.weather.gov/media/publications/Aware/94spring-aware.PDF#page=24).
- **6 January 2003:** [NWS Instruction 10-1605](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016005a.pdf#page=1) superseded the 1994 manual. Section 2 describes documentation and verification responsibilities; section 4 requires electronic monthly submissions within 60 days, including reports for months without events.
- **26 August 2004:** The [revised instruction](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016005c.pdf#page=1) explicitly changed direct and indirect death definitions. Its disclaimer also states that some external-source information may remain unverified.

[NOAA's database history](https://www.ncei.noaa.gov/access/storm-events-database/database-details) dates comprehensive event-type coverage to 1996. Its [FAQ](https://www.ncei.noaa.gov/access/storm-events-database/faq) describes the October 2006 database transition and October 2007 map-based location entry. Coverage, storage precision and reporting requirements are distinct from demonstrated accuracy. The 2005–2025 target does not presume that subsequent recording rules remained unchanged.

## Reproduce the tables

Run from the repository root after [Julia setup](../README.md#julia-tools). The scripts use `gzip` and Info-ZIP `unzip`. Keep the original archives in `data/raw/`. The [3DLNews2 manifest](manifests/3dlnews2.toml) gives the expected ZIP path and checksum for a manual Globus transfer.

```bash
julia --project=. scripts/retrieve_data.jl fetch noaa data/raw data/local/noaa-fetch.toml > data/local/noaa-fetch.log 2>&1
julia --project=. scripts/download_news.jl > data/local/news-download.log 2>&1
julia --project=. scripts/news_status.jl > data/local/news-status.log 2>&1
julia --project=. scripts/clean_noaa.jl > data/local/clean-noaa.log 2>&1
julia --project=. --threads=8 scripts/clean_news.jl > data/local/clean-news.log 2>&1
```

The news cleaner builds compressed JSON Lines files in `data/clean/news/` on the first run. Subsequent runs verify the inputs and recount the existing files. To refresh the tables from the cleaned articles alone, run `julia --project=. --threads=8 scripts/summarize_downloaded_news.jl`. Raw files, cleaned articles and temporary files in `data/local/` are ignored by Git.

With `--prune`, the NOAA cleaner removes out-of-period annual exports from the selected snapshot after verifying all required files. The news cleaner removes only checksum-matched files in the excluded CommonsWire snapshot, whose index lacks outlet states. It preserves both mixed news archives.
