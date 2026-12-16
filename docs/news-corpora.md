# Historical US news corpus map

The focus is **long historical reporting across US regions**, especially the
decades before 2025. Publication periods below describe the news, not when someone
released or updated a dataset. Public downloads take priority; licensed alternatives,
archives requiring reconstruction and unusable leads remain visible.

The [machine-readable map](../data/corpora.toml) contains **33 sources or access
routes**, with geography, document format, dates, size, rights, access references
and unresolved limitations. This covers the main relevant corpus/archive families
identified in the search; it is not a claim to have enumerated every local publisher.
Unknown coverage and sizes are labelled explicitly.

## Long-span article corpora

| Source | Historical period and geography | Local acquisition and qualifications |
|---|---|---|
| [LA Times](https://huggingface.co/datasets/Astris/LA-Times) | Downloaded shards: 1994–2024; one California-based outlet | Already local, 4.90 GB. It does not represent uniform California or national reporting. |
| [3DLNews2](https://github.com/wm-newslab/3DLNews2) | Advertised 1995–2024; local media across all US states | Free Globus account; about 7 GB processed, with article `content` documented. Separate HTML is about 247 GB. Exact transfer links are in the map. Search/social selection and actual publication dates need inspection. |
| [NEWSROOM](https://lil.nlp.cornell.edu/newsroom/download/index.html) | 1998–2017; 38 major publications | Original complete-text access requires its licence form. A public mirror file responds successfully, but its presence does not settle publisher rights. The documented `date` is archive capture time. |
| [Newswire](https://huggingface.co/datasets/dell-research-harvard/newswire) | 1878–1977; US newspaper wire reproductions | Public yearly JSON. The 1950 file endpoint was verified. Card declares CC BY 4.0 and public-domain wire texts. Wire selection omits local-only reporting. |
| [American Stories](https://huggingface.co/datasets/dell-research-harvard/AmericanStories) | Historical US papers through 1963 | Public yearly archives; 1950 endpoint verified. Structured scans preserve article associations, but local decoding and OCR/association checks are needed. Dataset declares CC BY 4.0. |

**3DLNews2 is the clearest long-period, geographically broad acquisition lead.**
The collection's [release notes](https://github.com/wm-newslab/3DLNews2/releases)
explicitly document full article content in processed records. Its nominal span
does not prove dense coverage of each outlet/year. Authenticated transfer and a
body inventory have not been performed.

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
| [Chronicling America](https://www.loc.gov/collections/chronicling-america/datasets/) | Many US local titles through 1963 | Public batch OCR downloads with checksums and issue metadata. Pages require article segmentation. Retain [item rights qualifications](https://www.loc.gov/collections/chronicling-america/about-this-collection/rights-and-access/). |
| [US-PD-Newspapers](https://huggingface.co/datasets/PleIAs/US-PD-Newspapers) | Historical LOC-derived newspapers | Downloadable OCR packaging; inspect boundaries and file inventory. It shares source material with Chronicling America. |
| [California Digital Newspaper Collection](https://cdnc.ucr.edu/) | Local historical papers beyond Los Angeles, including Inland Empire/coastal leads | Confirm actual digitized issues and permitted text exports. A [library title span](https://www.sanbernardino.gov/308/Information-Databases) can exceed the [open digital run described by county archives](https://content.govdelivery.com/accounts/CASANBE/bulletins/198956c). |
| [Florida Digital Newspaper Library](https://ufdc.ufl.edu/fdnl) | Long county/title holdings; La Gaceta's title set lists 1922–2024 | The library [documents bulk listed-file downloads and OAI metadata](https://lts.uflib.ufl.edu/supported-systems/uf-digital-collections/). Article segmentation, OCR, gaps and item rights need checking. |
| [Portal to Texas History](https://texashistory.unt.edu/api/) | Long historical local-title holdings | Public APIs need no key. Use collection/item identifiers and check [download availability](https://texashistory.unt.edu/help/guide/downloading/) per item; searchable does not mean complete text is downloadable. |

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
| [All the News 2.0 mirror](https://huggingface.co/datasets/rjac/all-the-news-2-1-Component-one) | 2016–2020; about 2.69 million rows | Working pinned shard verified, but short interval and publisher terms unresolved. |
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

## What was actually checked

The file listings and pinned historical endpoints were checked for NEWSROOM,
All the News, Newswire and American Stories. All four endpoint probes returned
HTTP 200 with the expected binary/JSON content type. Exact revisions, URLs and
individual file sizes are in the map. These were metadata/header checks: no new
article archive was downloaded, and a complete-body audit is not claimed.

The local NOAA source snapshot was checked independently: **235 files,
360,753,215 bytes, all matching the recorded SHA-256 values**. Its national annual
exports remain outside Git. The [source registry](../data/sources.toml) records the
verification, and [retrieval instructions](../data/README.md) remain available.

The strongest public long-span acquisition lead is 3DLNews2; NEWSROOM requires
dating/terms checks, while Newswire and American Stories offer historical material
with early-reference limitations. No checked source establishes complete newspaper
coverage across NOAA's full national history.
