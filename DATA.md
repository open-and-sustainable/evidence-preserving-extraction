# Source data

No source datasets are distributed in this repository or its software archive.
The [source registry](data/sources.toml) records acquired collections; the
[acquisition manifests](data/manifests) retain original URLs, revisions, sizes and
SHA-256 checksums. The [retrieval guide](data/README.md) supplies quiet Julia commands.

| Collection | Local material | Relative location |
|---|---|---|
| NOAA Storm Events | Nationwide details, fatalities and locations, 1950–2026; 231 annual archives plus four supporting files; 360,753,215 bytes | `noaa-storm-events/2026-11-01/` |
| LA Times | Eight Parquet shards plus source metadata; 4,898,665,526 bytes; 2,229,902 articles in the downloaded shards | `news/latimes/2026-11-01/` |
| Supporting assets | Census/NWS/GeoNames geography and Gemma/Qwen tokenizer files, with separate acquisition manifests | `gazetteer/` and `models/` |

Paths are relative to the external `WEATHER_EXTREMES_DATA` directory. The current
machine's existing store remains `/home/riccardo/data/weather-extremes-corpus`.
The LA Times shards include dates outside the illustrative 1996–2018 source window;
1,975,536 downloaded articles fall within that interval. These counts describe
outlet holdings, not confirmed weather claims or comprehensive California coverage.
The latest NOAA year is partial and historical event-type coverage changes.

The local NOAA snapshot has been reverified: all 235 files match their recorded
SHA-256 checksums (360,753,215 bytes). The verification is recorded in
[`data/sources.toml`](data/sources.toml).

## Rights

NOAA identifies its data as public-domain information in the US. Retain attribution,
applicable third-party notices and the distinction between original and modified
government material. No project licence is imposed on the underlying federal data.
[NCEI policy](https://www.ncei.noaa.gov/sites/default/files/2023-12/NCEI%20PD-10-2-02%20-%20Open%20Data%20Policy%20Signed.pdf),
[NWS reuse conditions](https://www.weather.gov/index.php/disclaimer).

The pinned [LA Times dataset card](https://huggingface.co/datasets/Astris/LA-Times/blob/main/README.md)
does not establish article redistribution permission. Its availability through a
public repository is separate from the newspaper's copyright. Users obtain their
own access under applicable conditions. Full texts, copied evidence and raw model
requests/responses are excluded from the software release.

Geography, tokenizers and model weights retain source-specific terms. Original
software/documentation use [Apache-2.0](LICENSE); original project-authored results
use [CC BY 4.0](LICENSE-RESULTS.md), subject to its third-party exclusions.

## Additional news corpora

The [historical corpus map](docs/news-corpora.md) examines long US reporting periods
to complement LA Times. The [catalogue](data/corpora.toml) records 33 sources/access
routes with document structure, dates, sizes, rights and download conditions.
Listing a source does not mean it has been downloaded, licensed for this use or
selected for an experiment.
