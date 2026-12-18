#lang sciencelogo
workflow "Reliability and cost of information extraction with large language models"
about "Compare how accurately models recover reported damage and its causes, and measure the cost of each task."
author [name = "Riccardo Boero" orcid = "0000-0002-7468-9096" contribution = "Designed the workflow and wrote its ScienceLogo representation."]

performer researcher [kind = "human" role = "study design and interpretation"]
performer analysis [kind = "software" role = "sampling and statistical analysis"]
performer model [kind = "AI" role = "information extraction"]

resource osf [doi = "10.17605/OSF.IO/VC4R3" registered = "2026-12-18"]
resource news [collections = ["3DLNews2" "Media Storms/NELA"] article-count = 2747882]
resource noaa [name = "NOAA Storm Events" first-year = 2005 last-year = 2025]
resource study [kind = "study records"]

include "activities.rkt"
include "stages/registration.rkt"
include "stages/pilot.rkt"
include "stages/protocol.rkt"
include "stages/sampling.rkt"
include "stages/extraction.rkt"
include "stages/comparison.rkt"
include "stages/interpretation.rkt"

phase Registration
  about "Record the plan and disclose prior work in the [OSF registration](https://doi.org/10.17605/OSF.IO/VC4R3)."
  [Register]

phase Analysis
  about "Use a pilot to plan paired comparisons on an independent sample."
  [Pilot Plan Sample Extract Compare]

phase Interpretation
  about "Relate changes in reliability to their possible causes and costs."
  [Interpret]

must stages in order [Register Pilot Plan Sample Extract Compare Interpret]
must do score-claims
must do compare-events
