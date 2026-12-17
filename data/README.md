# Data inputs and coverage

The target interval for news and NOAA comparisons is **2005–2025 inclusive**, recorded in [the source configuration](../config/sources.toml). News acquisition is disabled pending selection of sources covering that interval.

## Local holdings

| Input | Archived period | Files | Size | Research-use basis |
|---|---|---:|---:|---|
| NOAA Storm Events | 1950–2026; latest year partial | 234 | 360.7 MB | [NOAA public-domain data](https://www.ncei.noaa.gov/access/storm-events-database/) |

The NOAA copy contains 231 annual CSV archives and three format documents. The complete archival copy is retained; the comparison target is 2005–2025.

No news corpus is currently stored locally. American Stories and Newswire acquisition entries are disabled in the [registry](sources.toml). Their [availability snapshot](coverage/acquisition.csv) records zero retained files. [Excluded inputs](excluded.csv) document earlier source assessments.

Raw inputs belong in `data/raw/`; caches and logs belong in `data/local/`. Both directories are ignored by Git. Published files contain source metadata and aggregate tables.

## Government reporting requirements and changes

- **3 August 1993:** [Public Law 103-62, the Government Performance and Results Act](https://www.govinfo.gov/content/pkg/STATUTE-107/pdf/STATUTE-107-Pg285.pdf), established a federal performance-measurement framework, with phased implementation. [NWS policy 10-16, section 4, dated 1 May 2014](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016c.pdf#page=3), explicitly connects performance verification and validation to that Act. This is a program-performance requirement, rather than independent certification of every Storm Events damage claim.
- **1 July 1994:** The Storm Data manual revision introduced Paradox-based preparation, editing and upload. Its implementation date is documented in the [contemporary NWS newsletter](https://www.weather.gov/media/publications/Aware/94spring-aware.PDF#page=24).
- **6 January 2003:** [NWS Instruction 10-1605](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016005a.pdf#page=1) superseded the 1994 manual. Section 2 describes documentation and verification responsibilities; section 4 requires electronic monthly submissions within 60 days, including reports for months without events.
- **26 August 2004:** The [revised instruction](https://www.weather.gov/media/directives/010_pdfs_archived/pd01016005c.pdf#page=1) explicitly changed direct and indirect death definitions. Its disclaimer also states that some external-source information may remain unverified.

[NOAA's database history](https://www.ncei.noaa.gov/access/storm-events-database/database-details) dates comprehensive event-type coverage to 1996. Its [FAQ](https://www.ncei.noaa.gov/access/storm-events-database/faq) describes the October 2006 database transition and October 2007 map-based location entry. Coverage, storage precision and reporting requirements are distinct from demonstrated accuracy. The 2005–2025 target does not presume that subsequent recording rules remained unchanged.

## Retrieval and verification

The [registry](sources.toml) and [manifests](manifests) record source URLs, revisions, sizes and SHA-256 checksums. The default retrieval command selects only enabled inputs; currently that is NOAA. See the main README for Julia setup and verification commands.
