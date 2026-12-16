# Broadening news coverage beyond LA Times

LA Times alone provides a narrow view of a nationwide benchmark. A larger news
corpus must supply complete source documents and adequate reporting across several
regions and periods. Outlet headquarters, archive start dates and crawl timestamps
do not establish where or when the reported impacts occurred.

## Strongest acquisition candidates

| Source | Coverage and access | Assessment |
|---|---|---|
| [3DLNews2](https://github.com/wm-newslab/3DLNews2) | All US states; long historical span; processed collection about 7 GB through Globus | First option for long-period regional breadth. Its [current release](https://github.com/wm-newslab/3DLNews2/releases) documents article bodies, reducing the need to obtain the separate HTML archive. Search/social sampling still needs a coverage audit. |
| [Infini-News v2](https://huggingface.co/datasets/ruggsea/infini-news-corpus) | News bodies from 2016–2026 crawl months, partitioned by month/year | First option for broader recent coverage. Select and audit English US publishers before a bounded acquisition; the full release is about 1.67 TB. |
| [CC-News](https://commoncrawl.org/blog/news-dataset-available) | Original WARC captures since 2016 | Alternative when original pages are needed, with greater extraction work. It is the upstream source of Infini-News, not independent corroboration. |

For 3DLNews2, the advertised 1995–2024 interval differs from the documented
Google-query windows starting in 1996. Measure actual publication dates and
outlet/year holdings. Infini-News documents a [filtered search API](https://infini-news.uni-graz.at/api),
but phrase-query results alone cannot define an unbiased article sampling frame.

## Promising sources with unresolved access

[USLNDA](https://github.com/wm-newslab/USLNDA) documents an ongoing nationwide
local-news archive, crawl indexes and a processed six-month snapshot. However,
the live [Internet Archive metadata](https://archive.org/metadata/us-local-news-data)
marks its collection restricted/hidden, while its crawl-index URL returned HTTP 200
to a header request. Index access is promising; article-payload access and actual
dates still require verification. The index files are themselves large.

[NELA-Local](https://arxiv.org/abs/2203.08600) is a good shorter-period geographic
fit: 313 local outlets during April 2020–December 2021. Its DOI resolves, but the
public [versions endpoint](https://dataverse.harvard.edu/api/datasets/5741650/versions)
returned no versions in this check. A working corpus download remains unconfirmed.

## Regional and other complements

Gothamist (New York City), MinnPost (Minnesota), VTDigger (Vermont) and the Texas
Tribune are regional archive leads, with access conditions and actual full-text
coverage still to establish. [CommonsWire](https://huggingface.co/datasets/obadakr/commonswire)
offers article-level rights metadata, but US local coverage is not established.
[American Stories](https://huggingface.co/datasets/dell-research-harvard/AmericanStories)
is a historical option with OCR and early-benchmark limitations. Source links and
individual checks are in the [catalogue](../data/corpora.toml).

## Implications for the case study

The practical priorities are 3DLNews2 for geographic and historical breadth and
Infini-News for broader recent reporting. They are candidates, not selected study
inputs. No new article corpus has been downloaded.

Measure usable coverage by outlet, region and year before defining the comparison
population. Do not interpret NOAA events outside that news coverage as extraction
failures. Preserve small impacts, missing bodies, duplicate stories and uncertain
dates in coverage assessments. Public access also does not settle publisher rights;
data and text-bearing outputs remain outside this software repository.
