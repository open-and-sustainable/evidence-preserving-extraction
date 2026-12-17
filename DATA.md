# Source data

No source datasets are distributed in this repository or its software archive.
The [source registry](data/sources.toml) records acquired collections; the
[acquisition manifests](data/manifests) retain original URLs, revisions, sizes and
SHA-256 checksums. The [retrieval guide](data/README.md) supplies quiet Julia commands.

| Collection | Local material | Relative location |
|---|---|---|
| NOAA Storm Events | Nationwide details, fatalities and locations, 1950–2026; 231 annual archives plus four supporting files; 360,753,215 bytes | `noaa-storm-events/2026-11-01/` |
| LA Times | Eight Parquet shards plus source metadata; 4,898,665,526 bytes; 2,229,902 articles in the downloaded shards | `news/latimes/2026-11-01/` |
| 3DLNews2 | Complete 7,771,863,719-byte ZIP; 18,823 files including 9,084 preprocessed partitions, with file-year labels 1995–2024 | `news/3dlnews2/2026-12-17/` |
| NEWSROOM development split | 108,837 article texts; archive capture dates 1998–2016; 235,258,225 bytes | `news/newsroom/2026-12-17/` |
| Newswire, 1950 | 42,089 wire-story records; 564,087,023 bytes | `news/newswire/2026-12-17/` |
| American Stories, 1950 | 54,883 scan JSON files containing 745,085 associated article regions; 585,498,532-byte archive | `news/american_stories/2026-12-17/` |
| All the News, shard 0 | 74,692 records dated 2016–2019; 228 empty bodies; 193,041,056 bytes | `news/all_the_news/2026-12-17/` |
| The Southwester, Washington DC | All 279 listed OCR text files; archive labelled 1964–2014; 18,638,650 text bytes | `news/ia_southwester/2026-12-17/` |
| Agawam Independent, Massachusetts | All 417 listed issue OCR text files, 1961–1972 with gaps; 28,594,833 text bytes | `news/ia_agawam/2026-12-17/` |
| Internet Archive issue samples | Full text and layout XML: Washington Post 1950-01-01, Pomona Progress Bulletin 1970-01-01, News Enterprise 2012-03-25; 28,170,591 bytes | `news/ia_issue_samples/2026-12-17/` |
| Dallas Voice, Texas | Complete 1996-05-03 issue as 52 page OCR files plus IIIF manifest; 16,522,759 bytes | `news/texas_sample/2026-12-17/` |
| La Gaceta, Florida | Complete listed PDF and extracted text for 2016-05-27; 90,038,591 bytes | `news/florida_sample/2026-12-17/` |
| Supporting assets | Census/NWS/GeoNames geography and Gemma/Qwen tokenizer files, with separate acquisition manifests | `gazetteer/` and `models/` |

Paths are relative to the external `WEATHER_EXTREMES_DATA` directory.
The LA Times shards span 1994–2024.
The latest NOAA year is partial and historical event-type coverage changes.

The local NOAA snapshot has been reverified: all 235 files match their recorded
SHA-256 checksums (360,753,215 bytes). The verification is recorded in
[`data/sources.toml`](data/sources.toml).

The additional news downloads contain **762 registered files, 9,531,713,979 bytes**.
The [availability and format inventory](data/manifests/news-availability-2026-12-17.toml)
records their scope and measured structure. The archive bundles contain issue or
multi-issue text; article segmentation is required. Original transport ZIP files
are retained locally alongside their extracted text files.

3DLNews2's complete ZIP passed its archive CRC checks and matches the byte count
reported by Globus. Four inspected newspaper partitions match their archived
copies. Their content and date findings are recorded in the
[acquisition manifest](data/manifests/3dlnews2-2026-12-17.toml).

## Rights

NOAA identifies its data as public-domain information in the US. Retain attribution,
applicable third-party notices and the distinction between original and modified
government material. No project licence is imposed on the underlying federal data.
[NCEI policy](https://www.ncei.noaa.gov/sites/default/files/2023-12/NCEI%20PD-10-2-02%20-%20Open%20Data%20Policy%20Signed.pdf),
[NWS reuse conditions](https://www.weather.gov/index.php/disclaimer).

The pinned [LA Times dataset card](https://huggingface.co/datasets/Astris/LA-Times/blob/main/README.md)
does not establish article redistribution permission. Its availability through a
public repository is separate from the newspaper's copyright. Users obtain their
own access under applicable conditions.

The additional corpora retain their own dataset and publisher terms, recorded in
their acquisition manifests. The Florida sample mixes English and Spanish, and its
metadata retains publisher copyright. Internet Archive issue rights vary by item.

Geography, tokenizers and model weights retain source-specific terms.
Software and documentation use [Apache-2.0](LICENSE).

## Additional news corpora

The [historical corpus map](docs/news-corpora.md) examines long US reporting periods
to complement LA Times. The [catalogue](data/corpora.toml) records 36 sources/access
routes with document structure, dates, sizes, rights and download conditions.
Entries distinguish local holdings, article corpora, licensed collections,
newspaper archives and discovery services.
