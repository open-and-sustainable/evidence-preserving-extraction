# Source data: organization and retrieval

This directory contains **metadata and instructions only**. Source datasets,
including NOAA and news articles, are omitted from Git and the software archive.
The [.gitignore](../.gitignore) permits only this file and the two TOML catalogues
under `data/`. Original data rights are described in [DATA.md](../DATA.md).

## Existing organization

[`sources.toml`](sources.toml) is the registry of the two acquired collections.
It pins their original acquisition manifests, file counts, byte sizes and manifest
checksums. The manifests in `../sources/` list every original URL and file checksum.
[`corpora.toml`](corpora.toml) is a separate survey of possible additional sources;
being listed there does not mean a corpus has been acquired or selected.

Keep the current data store outside the repository, retaining the original paths
used by saved runs:

```text
$WEATHER_EXTREMES_DATA/
  noaa-storm-events/2026-11-01/
    raw/                       annual details, fatalities and locations CSV.gz
    index.html                 original download listing
    README                     source format documentation
    *.pdf                      original format documentation
    california-1996-2018.csv    derived audit export, not an original download
  news/latimes/2026-11-01/
    raw/                       eight original Parquet shards
    README.md                  pinned source card
    files.json                 original source file listing
  gazetteer/                   supporting geography, with separate manifests
  models/                      tokenizer assets, not model weights
  experiments/                 derived inputs, responses and diagnostic outputs
  source-assessments/          earlier access probes, not admitted corpora
```

The existing default store is `/home/riccardo/data/weather-extremes-corpus`.
Do not move or relabel it during repository cleanup: completed experiments depend
on these recorded paths. On another machine, reproduce the relative structure
under an explicitly chosen `WEATHER_EXTREMES_DATA`.

## Inspect or verify the pinned files

The Julia retrieval tool uses standard libraries only. `plan` checks paths and
sizes without network access; `verify` additionally reads each file to check its
SHA-256. Neither command parses articles or contacts a model.

```bash
export WEATHER_EXTREMES_DATA=/home/riccardo/data/weather-extremes-corpus
julia scripts/retrieve_data.jl plan all "$WEATHER_EXTREMES_DATA" /tmp/data-plan.toml > data-plan.log 2>&1
julia scripts/retrieve_data.jl verify all "$WEATHER_EXTREMES_DATA" /tmp/data-verification.toml > data-verification.log 2>&1
```

Choose a new report path each time. Use `noaa` or `latimes` instead of `all` for
one collection. Reports record per-file findings and missing byte totals without
embedding source text. A successful plan with missing files is a plan, not a claim
that the data are present; successful verification requires every file to match.

## Retrieve the original snapshot

`fetch` is the explicit network action. It retrieves missing files from the exact
URLs in the saved manifests, checks byte sizes and SHA-256, and installs each file
only after verification. Already matching files are retained. A changed existing
file stops acquisition before downloads begin; it is never overwritten.

```bash
julia scripts/retrieve_data.jl fetch noaa "$WEATHER_EXTREMES_DATA" /tmp/noaa-retrieval.toml > noaa-retrieval.log 2>&1
julia scripts/retrieve_data.jl fetch latimes "$WEATHER_EXTREMES_DATA" /tmp/news-retrieval.toml > news-retrieval.log 2>&1
```

Users must have applicable access rights to each source. A public download link
does not confer a redistribution licence. The LA Times files are pinned to
Hugging Face revision `67b0901083f16a8b74d5f9640b32cb8742febe2c`.

An upstream server can remove or revise old files. NOAA's directory listing and
supporting documents are especially liable to change. A failed historic checksum
is reported as unavailable or changed; the tool does not substitute a newer file,
invent the old listing or change the recorded snapshot. Exact restoration then
requires an independently retained copy of those original files. Downloading
article bodies and restoring every original acquisition sidecar are distinct checks.

## Make a fresh acquisition

For a new snapshot, the original acquisition entry points remain available:

```bash
julia --project=. scripts/fetch_storm_events.jl "$WEATHER_EXTREMES_DATA" YYYY-MM-DD 1950 2026 > noaa-download.log 2>&1
julia --project=. scripts/fetch_latimes.jl "$WEATHER_EXTREMES_DATA" YYYY-MM-DD > news-download.log 2>&1
```

Replace `YYYY-MM-DD` with the actual retrieval date and choose a snapshot that does
not already have a manifest. The scripts reject an existing acquisition manifest.
They write fresh `sources/noaa-storm-events-YYYY-MM-DD.toml` and
`sources/latimes-YYYY-MM-DD.toml` records. NOAA selects exports from its current
listing; LA Times retains the dataset revision and eight shards configured in
[`config/sources.toml`](../config/sources.toml). Neither command makes the current
NOAA files identical to a previous snapshot. Both require network access, and
the news acquisition also uses the system `curl` command; NOAA uses `gzip` for
archive integrity checks. Instantiate the Julia environment as in the main README.

The California CSV is a derived coverage audit. Its producer is
[`scripts/profile_sources.jl`](../scripts/profile_sources.jl), which takes
`DATA_ROOT SNAPSHOT_DATE`, reads the matching NOAA/news manifests and follows
the study window in `config/sources.toml`. It also reads news bodies for structural
samples. Do not rerun it over a completed snapshot during a metadata inventory;
use a new acquisition and configuration when a new audit is intended. It is not
part of the raw-file restoration command.

## Additional corpora

See the [corpus survey](../docs/corpus-survey.md) for access routes, documented
periods and unresolved checks. The machine-readable catalogue preserves a separate
retrieval route and next check for every candidate, including sources whose links
failed or whose text is unsuitable. Candidate collection does not select a new
region, sampling design or evaluation protocol.
