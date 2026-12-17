# Historical US news corpus map

The focus is **long historical reporting across US regions**, especially the
decades before 2025. Publication periods below describe the news, not when someone
released or updated a dataset. Public downloads take priority; licensed alternatives,
archives requiring reconstruction and unusable leads remain visible.

The [machine-readable map](../data/corpora.toml) contains **36 sources or access
routes**, with geography, document format, dates, size, rights, access references
and unresolved limitations. Entries distinguish article corpora, newspaper
archives, publisher archives and discovery services. Unknown coverage and sizes
are labelled explicitly.

## Verified local downloads

The following files were downloaded and parsed on **2026-12-17**. Acquisition
manifests record exact URLs, sizes and SHA-256 checksums; the
[availability inventory](../data/manifests/news-availability-2026-12-17.toml)
records the inspected scope and format. Publication dates and publisher locations
below describe the source holdings.

| Source | Material now local | Format and observations |
|---|---|---|
| [3DLNews2](https://github.com/wm-newslab/3DLNews2) | Complete **7.77 GB ZIP**, **18,823 files**, including **9,084 preprocessed partitions** with file-year labels **1995–2024** and **51 state/DC codes** | Archive size and ZIP CRC verified. Four newspaper files inspected and matched to their archived copies. Text availability and publication dates vary; see the checks below. |
| NEWSROOM | Complete development split: **108,837 texts**, 235 MB; archive captures **1998–2016** | JSONL.gz; all records parsed, with text, URL and capture date present. The supplied date is not an original publication timestamp. |
| Newswire | Complete **1950** JSON file: **42,089 stories**, 564 MB | Article text and reproduction dates; no empty article fields. Newspaper metadata includes tuple-formatted strings. Wire stories include international reporting. |
| American Stories | Complete **1950** archive: **54,883 scans**, **745,085 associated article regions**, 585 MB compressed | All scan JSON parsed. There are 94 title strings; 16,908 scans have an empty state field and 12,758 have no page number. Scan IDs and issue dates remain available. Cross-page completeness requires inspection. |
| All the News | One complete Parquet shard: **74,692 records**, **2016–2019**, 193 MB | Seven publications in this shard; 228 empty bodies. It is one of 36 shards. |
| [The Southwester](https://archive.org/details/Southwester) | **All 279 listed text files**, 18.64 MB; **Southwest Washington, DC**, archive labelled **1964–2014** | Mixture of multi-year, annual and monthly bundles. Each file matches provider size/SHA-1; the shortest OCR file contains only 146 characters. Article segmentation and issue-gap checks are needed. |
| [Agawam Independent](https://archive.org/details/AG_IND_1961_1972) | **All 417 listed text files**, 28.59 MB; **Agawam, Massachusetts**, **1961-11-30–1972-05-18** | Dated issue files with gaps. Each file matches provider size/SHA-1. Article segmentation is needed. |
| Internet Archive issue samples | Washington Post **1950-01-01**; Pomona Progress Bulletin, **California, 1970-01-01**; News Enterprise, **Elizabethtown, Kentucky, 2012-03-25** | Complete issue text and DjVu layout XML for all three; all six files match provider size/SHA-1. These prove access to individual issues, not a continuous title run. |
| [Dallas Voice](https://texashistory.unt.edu/ark:/67531/metapth616245/) | Complete **1996-05-03** issue, **Dallas, Texas**: all **52 OCR pages** and IIIF manifest, 16.52 MB | Downloaded and parsed page/word annotations, with coordinates. Requires article segmentation. |
| [La Gaceta](https://ufdc.ufl.edu/UF00028296/01193) | Complete listed PDF and extracted text for **2016-05-27**, **Tampa, Florida**, 90.04 MB | Actual PDF/text downloads confirmed through the library's citation/downloads API. Text mixes English and Spanish; publisher copyright is retained. |

The existing LA Times copy was also read: **2,229,902 records**, with text, URL and
date fields present; stored dates span **1994-01-16–2024-04-12**.
These checks establish the structure of the downloaded files. The issue-based
archives still need article boundaries and continuations resolved before they
provide individual Source texts for extraction.

## 3DLNews2 text and date checks

The complete archive is available through a
[direct HTTPS URL](https://g-e840e1.746abe.8540.data.globus.org/3DLNews2.zip).
Its four Google media groups each contain 1,530 preprocessed state/year files;
Twitter contributes a further 2,964 preprocessed files. These are file/query-year
partitions. Their names alone do not establish article publication periods.

Four newspaper files were parsed in full, and their SHA-256 values match the
corresponding members of the downloaded ZIP. The source article flag and stored
fetch status were inspected alongside `content` and `publication_date`.

| File label | URL records | Nonempty `content` | Source-flagged news URLs (without text) | Parseable dates outside file year / all parseable dates |
|---|---:|---:|---:|---:|
| California 1996 | 106 | 26 | 39 (13) | 16 / 26 |
| Florida 1996 | 1,525 | 312 | 462 (150) | 137 / 285 |
| Minnesota 2005 | 11,676 | 5,226 | 8,772 (3,546) | 3,623 / 3,627 |
| Texas 2014 | 6,166 | 2,799 | 4,166 (1,367) | 288 / 2,502 |

Some source-flagged news records have HTTP 200 metadata and empty text; others
retain text alongside a non-200 status. The stored `location` describes the media
outlet. The [manifest](../data/manifests/3dlnews2-2026-12-17.toml) preserves these
counts, the source flags and the inspected member checksums. The complete source
archive is retained unchanged.

## Long-span article corpora

| Source | Historical period and geography | Local acquisition and qualifications |
|---|---|---|
| [LA Times](https://huggingface.co/datasets/Astris/LA-Times) | Downloaded shards: 1994–2024; Los Angeles-based newspaper | Already local, 4.90 GB; eight Parquet shards and source metadata. |
| [3DLNews2](https://github.com/wm-newslab/3DLNews2) | State/query-year partitions labelled 1995–2024 | Complete 7.77 GB archive acquired through direct HTTPS. Inspected files contain article text alongside missing content and date/filename mismatches. Separate HTML is documented as about 247 GB and has not been acquired. |
| [NEWSROOM](https://lil.nlp.cornell.edu/newsroom/download/index.html) | Described as 1998–2017; 38 major publications | Public mirror development split downloaded and parsed, with 1998–2016 capture dates. Original release uses a licence form; publisher rights require assessment. |
| [Newswire](https://huggingface.co/datasets/dell-research-harvard/newswire) | 1878–1977; US newspaper wire reproductions | Complete 1950 file downloaded and parsed. Card declares CC BY 4.0 and public-domain wire texts. Wire selection omits local-only reporting. |
| [American Stories](https://huggingface.co/datasets/dell-research-harvard/AmericanStories) | Historical US papers through 1963 | Complete 1950 scan archive downloaded and parsed. Structured scans preserve article associations. Dataset declares CC BY 4.0. |

3DLNews2's [release notes](https://github.com/wm-newslab/3DLNews2/releases)
document article content in processed records. The local copy and inspected
availability are detailed above; the catalogue records both direct HTTPS and
Globus collection links.

NEWSROOM is a second long-period lead with a substantial dating qualification:
the [original format documentation](https://lil.nlp.cornell.edu/newsroom/download/index.html)
defines an Internet Archive timestamp. Use its article text, not its summary;
original publication information still needs assessment.

Newswire overlaps NOAA's calendar for 1950–1977, and American Stories for
1950–1963. These calendar overlaps do not imply uniform reference coverage:
[NOAA documents changes in recorded event types](https://www.ncei.noaa.gov/access/storm-events-database/database-details),
especially before 1996. These historical options therefore have different reference
coverage from the modern LA Times window.

## Long newspaper archives requiring OCR/article reconstruction

| Archive | Geographic and historical opportunity | Access and work still required |
|---|---|---|
| [Internet Archive Newspapers](https://archive.org/details/newspapers) | International parent collection with US title runs, including the DC and Massachusetts holdings above | Complete listed text bundles for two titles and three additional issue text/XML pairs are now local. Parent-item dates can describe multi-year bundles; use issue/file metadata. |
| [Chronicling America](https://www.loc.gov/collections/chronicling-america/datasets/) | Many US local titles through 1963 | Public batch OCR downloads with checksums and issue metadata. Pages require article segmentation. Retain [item rights qualifications](https://www.loc.gov/collections/chronicling-america/about-this-collection/rights-and-access/). |
| [US-PD-Newspapers](https://huggingface.co/datasets/PleIAs/US-PD-Newspapers) | Historical LOC-derived newspapers | Downloadable OCR packaging; inspect boundaries and file inventory. It shares source material with Chronicling America. |
| [California Digital Newspaper Collection](https://cdnc.ucr.edu/) | Local historical papers beyond Los Angeles, including Inland Empire/coastal leads | Direct site request returned HTTP 403; no CDNC issue acquired. A [library title span](https://www.sanbernardino.gov/308/Information-Databases) can exceed the [open digital run described by county archives](https://content.govdelivery.com/accounts/CASANBE/bulletins/198956c). The Pomona issue above was acquired from Internet Archive. |
| [Florida Digital Newspaper Library](https://ufdc.ufl.edu/fdnl) | Long county/title holdings; La Gaceta's title set lists 1922–2024 | La Gaceta 2016-05-27 PDF/text acquired through actual listed files. The library [documents listed-file downloads and OAI metadata](https://lts.uflib.ufl.edu/supported-systems/uf-digital-collections/). A full title/year inventory is still needed. |
| [Portal to Texas History](https://texashistory.unt.edu/api/) | Long historical local-title holdings | Dallas Voice 1996-05-03 acquired as a complete IIIF/OCR issue. One search request returned a browser challenge, while the issue's public IIIF and OCR endpoints worked. Title-wide acquisition remains to be inventoried. |

These are real archive leads, not ready article datasets. For Florida, the
[La Gaceta example](https://ufdc.ufl.edu/UF00028296/01193) includes publisher
copyright conditions. Its language history includes English alongside Spanish and
Italian, so it cannot be treated as an entirely English corpus. Equivalent title,
issue, language and rights checks are needed before acquisition.

## Licensed long-period alternatives

These are mapped for completeness; they do not satisfy the present preference for
immediate public downloads.

| Source | Historical coverage | Local-copy condition |
|---|---|---|
| [NYT Annotated Corpus, LDC2008T19](https://ir-datasets.com/nyt.html) | 1987–2007; about 1.8 million articles | Original structured archive under the [LDC/NYT agreement](https://catalog.ldc.upenn.edu/license/the-new-york-times-annotated-corpus-ldc2008t19.pdf). No licensed transfer attempted; LDC's documentation route showed maintenance. |
| [English Gigaword Fifth Edition](https://catalog.ldc.upenn.edu/LDC2011T07) | Multi-agency newswire, 1994–2010 | Original document corpus requires LDC access. Headline/lead-sentence derivatives are unsuitable substitutes. |
| [ProQuest US Newsstream](https://pq-static-content.proquest.com/collateral/media2/documents/brochure-usnewsstream.pdf) and historical products | Many local/regional backfiles from the 1980s onward | Confirm a local XML/data delivery licence. Institutions have [purchased downloadable collections](https://guides.lib.uchicago.edu/c.php?g=1001636&p=7286290), but browser subscriptions or cloud workbenches do not establish local bulk export rights. |
| [NewsBank](https://www.newsbank.com/integrated-collections) | Many regional titles with long twentieth-century backfiles | Local analytical-use delivery needs an appropriate agreement; [library guidance requires written TDM permission](https://guides.uflib.ufl.edu/TDM/licensed). |

## Regional archives that would need corpus collection

Gothamist (New York City area, archive lead from 2002), MinnPost (Minnesota,
publisher from 2007), VTDigger (Vermont, archive lead from 2009) and the Texas
Tribune remain relevant regional leads. They are individual publisher archives,
not verified packaged bulk releases. The map records their source pages; permitted
acquisition, complete bodies and continuous year coverage remain unverified.

## Shorter supplements and unresolved access

| Source | Historical contribution | Why it is secondary here |
|---|---|---|
| [TREC Washington Post](https://trec.nist.gov/data/wapost/) | 2012–2020; 728,626 articles/posts | Nine years and one outlet; approved agreements required. Official estimate: 2.4 GB compressed. |
| [All the News 2.0 mirror](https://huggingface.co/datasets/rjac/all-the-news-2-1-Component-one) | 2016–2020; about 2.69 million rows | One complete shard acquired and parsed; its records span 2016–2019. Short interval and publisher terms unresolved. |
| [Infini-News](https://huggingface.co/datasets/ruggsea/infini-news-corpus) | CC-News capture coverage begins in 2016; historical portion through 2024 is relevant | No demonstrated multi-decade publication coverage. Whole release is about 1.67 TB; historical/source subset unmeasured. |
| [CC-News](https://commoncrawl.org/blog/news-dataset-available) | Raw news captures from 2016 | Requires body extraction; upstream source of Infini-News, not separate coverage. |
| [RealNews](https://github.com/rowanz/grover/tree/master/realnews) | Release-specific Common Crawl news | Full release uses a request form; tiny debugging sample is not the corpus. No long regional frame verified. |
| [NELA-Local](https://arxiv.org/abs/2203.08600) | April 2020–December 2021; 313 local outlets | Short interval; public DOI metadata exists, but an accessible file version remains unconfirmed. |
| [USLNDA](https://github.com/wm-newslab/USLNDA) | Broad ongoing local-news preservation; historical start unverified | Processed snapshot is described as six months. Index access does not establish historical article-payload coverage. |
| [CommonsWire](https://huggingface.co/datasets/obadakr/commonswire) | Source-specific historical records beginning in 2001 | Per-article rights metadata is useful, but a long US local-news frame has not been established. |

## Exclusions and discovery-only routes

- **NOW:** the provider [documents deliberately missing words](https://www.corpusdata.org/limitations_now.asp), so downloaded text is unsuitable as intact Source text.
- **NELA-GT:** [some releases mask token runs](https://github.com/MELALab/nela-gt); this is distinct from NELA-Local.
- **ALNC:** the documented original release is short and the original links failed; no usable original archive was recovered.
- **Media Cloud:** [stored article bodies are not publicly downloadable](https://www.mediacloud.org/documentation/story-guide).
- **GDELT:** [indexes and URLs](https://gdeltproject.org/data.html) still require separate acquisition of original complete articles.
- **Common Crawl main archive and Wayback:** potential reconstruction routes; capture coverage and dates are not equivalent to an established newspaper corpus.

## Local inventory and retrieval

The [source registry](../data/sources.toml) identifies each acquired collection or
partition separately. [Retrieval instructions](../data/README.md) use its IDs to
restore or verify exactly the files in each manifest. Source text and PDFs remain
outside Git. The earlier local NOAA verification covers **235 files,
360,753,215 bytes**, matching their recorded SHA-256 values.
