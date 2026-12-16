# Candidate news corpora and archives

Reviewed on 2026-12-16. The [machine-readable catalogue](../data/corpora.toml)
records 37 collections or access routes, including the existing source and official
reports. This is a broad survey of relevant sources, not a claim that every possible
news archive has been found. Catalogue entries are not acquired datasets or an
agreed study design. No new corpus payloads were downloaded during this survey.

The immediate focus remains English documents about US regional impacts. A useful
candidate must preserve complete documents, publication information and outlet
provenance, with a retrieval route that can be recorded. A long advertised interval
does not establish dense local coverage. Publisher founding dates, search-query
windows, crawl timestamps and actual article publication intervals are different
quantities. Access and redistribution rights are also separate questions.

## Candidates to inspect first

These offer distinct advantages; none has yet replaced or supplemented the
downloaded LA Times corpus in an evaluation.

| Candidate | Documented interval | Main opportunity and unresolved check |
|---|---|---|
| [3DLNews2](https://github.com/wm-newslab/3DLNews2) | Google query windows 1996–2024; Twitter 2006–2024 | Long US local-news span. Check actual article dates and regional density under search/social sampling; Globus access is required. |
| [NELA-Local](https://arxiv.org/html/2203.08600) | April 2020–December 2021 | Shorter regional transfer test with local-outlet metadata. Inspect the deposited release, body integrity and terms. |
| [Infini-News v2](https://huggingface.co/datasets/ruggsea/infini-news-corpus/blob/main/README.md) | August 2016–April 2026 crawl months | Many potential local publishers; needs bounded file acquisition and outlet-level coverage checks. |
| [CommonsWire](https://huggingface.co/datasets/obadakr/commonswire) | Current card: 2001–2026, source-dependent | Explicit article licences and provenance. US local coverage remains unmeasured; the current card and paper describe different versions. |

## Individual publisher archive leads

These are acquisition opportunities rather than ready-made downloadable corpora.
Do not equate a public article, API or republication button with permission for
unlimited collection. The regional API observations below come from the existing
[November assessment](../sources/regional-source-assessment-2026-11-02.toml);
they have not been represented as freshly measured December coverage.

| Publisher | Regional value | Access or coverage issue |
|---|---|---|
| [Gothamist](https://gothamist.com/) | New York City area; prior API records reach 2002 | Recheck endpoint and use conditions; early records include short link posts. |
| [MinnPost](https://www.minnpost.com/about/) | Minnesota; publisher dates from 2007 | Prior API access is a lead; usable years and permissions remain unmeasured. |
| [VTDigger](https://vtdigger.org/about/) | Vermont; archive lead from 2009 | Prior API access is a lead; verify continuity, updates and use conditions. |
| [The Texas Tribune](https://www.texastribune.org/republishing-guidelines/) | Texas | Establish permitted archive retrieval and local-impact coverage. |
| [CalMatters](https://calmatters.org/about/republish/) | California | State-policy reporting and republication conditions require source-specific assessment. |
| [Grist](https://grist.org/about/promote/) | Environmental reporting | Topical coverage and republication conditions need inspection. |
| [States Newsroom affiliates](https://washingtonstatestandard.com/about/) | Multiple states | Inventory affiliates separately; launches, permissions and duplication differ. |
| [ProPublica](https://www.propublica.org/steal-our-stories) | US | Investigate coverage and permissions. |

## Historical collections

These may support an OCR or historical-transfer comparison. They do not offer a
direct substitute for a modern all-hazard NOAA benchmark: the agency documents
changing event-type coverage before 1996, including tornado-only records in
1950–1954. A matched historical design would therefore require explicit limitations.
[NOAA database details](https://www.ncei.noaa.gov/access/storm-events-database/database-details).

| Collection | Value | Main limitation |
|---|---|---|
| [American Stories](https://huggingface.co/datasets/dell-research-harvard/AmericanStories) | Reconstructed US articles in yearly files | Predominantly earlier material; OCR, segmentation and actual modern overlap need inspection. |
| [Newswire](https://huggingface.co/datasets/dell-research-harvard/newswire) | Historical wire articles, 1878–1977 | Reproduced wire selection misses local-only reporting. |
| [Chronicling America](https://www.loc.gov/collections/chronicling-america/datasets/) | Library of Congress batch OCR and page data | Page OCR requires article segmentation; use migrated API documentation. |
| [US-PD-Newspapers](https://huggingface.co/datasets/PleIAs/US-PD-Newspapers) | Convenient historical OCR packaging | Overlaps LOC material; boundaries and transformations need inspection. |
| [California Digital Newspaper Collection](https://cdnc.ucr.edu/) | Possible local titles beyond Los Angeles | Title/year coverage and permitted automated exports are not verified. |
| [Portal to Texas History](https://texashistory.unt.edu/api/) | Public programmatic access to Texas holdings | Item rights, issue coverage and article segmentation vary. |

For Chronicling America, retain the library's [rights qualifications](https://www.loc.gov/collections/chronicling-america/about-this-collection/rights-and-access/),
especially for later issues and third-party material. No historical source payload
will be included in this project's software release.

## Other full-text or raw-archive possibilities

| Source | Potential use | Remaining obstacle |
|---|---|---|
| [CC-News](https://commoncrawl.org/blog/news-dataset-available) | Original news WARC records since 2016 | Processing volume, dates, extraction and publisher rights. |
| [Common Crawl main archive](https://commoncrawl.org/overview) | Host/date capture retrieval | Irregular captures and document extraction; not a continuous news census. |
| [Common Pile news](https://huggingface.co/datasets/common-pile/news) | Includes some local publishers | Check full bodies, dates, transformations and individual source rights. |
| [English Wikinews](https://en.wikinews.org/wiki/Wikinews:Copyright) | Article/revision dumps with stated licences | Sparse local reporting, source dependence and date-specific licensing. |
| [NEWSROOM](https://lil.nlp.cornell.edu/newsroom/) | Long-period article/summary pairs | Confirm access and publication metadata; source articles, not summaries, are needed. |
| [RealNews](https://github.com/rowanz/grover/tree/master/realnews) | Common Crawl-derived article collection | Current original downloadable release and coverage are unverified. |

## Access barriers and unsuitable representations

Keeping these entries prevents the same failed or inappropriate leads from being
mistaken for available corpora later.

| Source | Current assessment |
|---|---|
| [ALNC](https://osf.io/f6bd8/) | Prior JHU/OSF/Internet Archive probes recovered no usable release; its documented original interval is short. |
| [All the News 2.0](https://components.one/datasets/all-the-news-2-news-articles-dataset/) | Original dataset URL redirected to a homepage during this review; a working original download was not recovered. |
| [NELA-GT](https://github.com/MELALab/nela-gt) | Documented releases mask token spans; unsuitable as the intact-source baseline. |
| [NYT Annotated Corpus](https://catalog.ldc.upenn.edu/docs/LDC2008T19/README) | Long interval, but LDC access and agreement required. |
| [TREC Washington Post](https://trec.nist.gov/data/wapost/) | Complete dated articles, but NIST agreements and approval required. |
| [Guardian Open Platform](https://www.theguardian.com/open-platform/terms-and-conditions) | AI and mining uses need appropriate authorization; the free API is not a generally usable route for this project. |
| [NOW](https://guides.library.ubc.ca/az/news-on-the-web-now) | Establish authorized full-document access and inspect release-specific text transformations first. |

## Discovery services and official reports

[Media Cloud](https://www.mediacloud.org/documentation/story-guide),
[GDELT](https://gdeltproject.org/data.html) and the
[Internet Archive](https://archive.org/developers/) can help locate sources or
captures. They are separate catalogue entries because URL/index access alone is
not an acquired whole-document corpus. Media Cloud explicitly withholds downloadable
stored article text. Do not use external hazard/event annotations to condition
the primary damage sample.

The catalogue also includes already-local NOAA narratives and the
[IEM NWS bulletin archive](https://mesonet.agron.iastate.edu/wx/afos/).
These can support paired-text or genre diagnostics, but share the NWS reporting
process with the benchmark and cannot establish independent journalistic validation.
The existing [official-report assessment](../sources/national-report-assessment-2026-11-02.toml)
records the small downloaded LSR probes, archive limits and preliminary/final
reporting distinction. They are not another downloaded newspaper corpus.

## Evidence still needed before adoption

Record the actual obtainable files and their immutable versions; dates and body
integrity by outlet; source rights and access conditions; geographic representation;
duplicate/syndicated material; and the compatible benchmark interval. Keep zero
coverage, missing timestamps and failed retrievals visible. Do not select only
large disasters or articles already known to mention damage. These are source
qualification checks, not a choice of hypotheses, sampling quotas or a registered
experimental workflow.
