# Data inventory and reuse

No source datasets are distributed in this repository or its planned software
archive, including sources that could lawfully be redistributed. The tracked
[`data/`](data/README.md) directory contains the source registry, candidate catalogue
and retrieval instructions. Existing local copies are preserved outside Git.

The existing data store is outside Git:

```text
/home/riccardo/data/weather-extremes-corpus
```

The repository rename did not move these files. Code uses `WEATHER_EXTREMES_DATA`
to locate the store. The paths below are relative to it. File lists, source URLs,
revisions, byte sizes and SHA-256 hashes are recorded in `sources/`.

On 2026-12-16, all 245 files listed in the NOAA and LA Times acquisition
manifests passed presence, size and SHA-256 checks. This was a file-integrity
inventory, with no article parsing or model calls.
[Verification record](sources/local-data-inventory-2026-12-16.toml).

## Material already downloaded

| Collection | Local material | Location and provenance |
|---|---|---|
| NOAA NCEI Storm Events | Nationwide annual exports for 1950–2026: 77 details, 77 fatalities and 77 locations files, plus four supporting files; 360,753,215 bytes in the acquisition manifest. The latest year is partial. | `noaa-storm-events/2026-11-01/`; [manifest](sources/noaa-storm-events-2026-11-01.toml) |
| California NOAA subset | 22,779 events in 8,321 episodes for 1996–2018, as recorded in the source coverage audit; 2,682,161-byte CSV. | `noaa-storm-events/2026-11-01/california-1996-2018.csv`; [coverage audit](sources/coverage-2026-11-01.toml) |
| LA Times news | Eight original Parquet shards from `Astris/LA-Times`, with their dataset card and file listing; 4,898,665,526 bytes. The coverage audit records 2,229,902 downloaded articles, spanning 1994–2024. | `news/latimes/2026-11-01/`; [download manifest](sources/latimes-2026-11-01.toml) and [shard coverage](sources/latimes-shard-coverage.toml) |
| News in the case-study window | The prior audit identifies 1,975,536 articles dated 1996–2018. This describes outlet coverage, including non-Californian and non-weather reports; it is not a set of confirmed impacts. | [Coverage audit](sources/coverage-2026-11-01.toml) |
| Reference geography | Census places, NWS zone/county mappings and GeoNames files used in deterministic comparison. | `gazetteer/`; corresponding `sources/` manifests |
| Model tokenizers | Pinned Gemma and Qwen tokenizer/configuration assets, approximately 48 MiB. These are not model weights. | `models/`; [Gemma manifest](sources/gemma4-tokenizer-2026-11-02.toml) and [Qwen manifest](sources/qwen3.8-tokenizer-2026-11-02.toml) |
| Development outputs | Saved requests, responses, comparison and verification artifacts, approximately 2.7 GiB. These include source text and are not an unrestricted public dataset. | `experiments/`; run manifests in `sources/` |

LA Times is the only downloaded newspaper corpus. ALNC and other candidates were
assessed but not acquired as usable corpora. Separate small access probes contain
NWS Local Storm Reports obtained through the Iowa Environmental Mesonet; they
are not a second newspaper corpus or a completed national report dataset.
See the [regional assessment](sources/regional-source-assessment-2026-11-02.toml)
and [official-report assessment](sources/national-report-assessment-2026-11-02.toml).

## Redistribution and licensing

### NOAA Storm Events

NOAA's open-data policy identifies its data as public domain in the United States.
The NWS permits reuse of its public-domain information subject to its notices,
including accurate attribution, no implied endorsement and no presentation of
modified material as an official government product. Retain any third-party notices.
These federal data are not relicensed as original project results.

The project retains the original files locally with snapshot details, source URLs
and checksums. The release supplies retrieval metadata rather than NOAA payloads.

Sources: [NCEI open-data policy](https://www.ncei.noaa.gov/sites/default/files/2023-12/NCEI%20PD-10-2-02%20-%20Open%20Data%20Policy%20Signed.pdf),
[NWS reuse conditions](https://www.weather.gov/index.php/disclaimer),
[official bulk exports](https://www.ncei.noaa.gov/pub/data/swdi/stormevents/csvfiles/).

### LA Times

The pinned dataset card at revision
`67b0901083f16a8b74d5f9640b32cb8742febe2c` has no declared reuse license.
Its availability on Hugging Face does not establish permission to redistribute
the newspaper articles. No such permission has been verified for this project.

Do not include full article text in Git, a project data release or a Zenodo code
archive. The same restriction review applies to sampled inputs, requests, responses,
quotes and review files that reproduce that text. The public release supplies
acquisition code, source manifests and reproduction instructions; users must
obtain source access under applicable terms. Our software and results licenses
grant no additional rights to the newspaper text.

Three historical observation configurations embed news passages and remain
local-only alongside the excluded review notes. Their original files are
preserved, and completed-run manifests still identify the corresponding artifacts.

Source: [dataset card](https://huggingface.co/datasets/Astris/LA-Times/blob/main/README.md).

### Other assets and original results

Reference geography, tokenizer files and model weights retain their source-specific
terms. This Git release contains their acquisition/provenance records, not a blanket
license for their redistribution. Model weights are managed by the local serving
runtime and are excluded from the software release.

Original code and project documentation use [Apache-2.0](LICENSE). Original
project-authored research results use [CC BY 4.0](LICENSE-RESULTS.md), to the extent
the project holds the relevant rights. Third-party material embedded in an output
keeps its own status. Numerical public-domain source observations remain public domain.

## Reproducing the source material

The [retrieval guide](data/README.md) documents the directory structure, quiet
foreground commands for both collections, checksum verification, restoration from
the original URL manifests and fresh acquisition under a new snapshot date.
The [source registry](data/sources.toml) pins the original manifests; the
[candidate catalogue](data/corpora.toml) records other corpora and access barriers.
The [survey](docs/corpus-survey.md) explains which candidates merit further inspection.
