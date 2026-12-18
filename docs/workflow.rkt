#lang sciencelogo
workflow "Reliability and cost of information extraction with large language models"
about "A report mentions hail and roof damage. Does it say that hail damaged the roof?
How certain is the source?

We use US news reports of direct weather damage to measure how well models
preserve these distinctions and how much each additional task costs."

include "stages/questions.rkt"
include "stages/pilot.rkt"
include "stages/sampling.rkt"
include "stages/extraction.rkt"
include "stages/comparison.rkt"
include "stages/implications.rkt"

phase Registration
  about "What did we commit to testing in the [OSF preregistration](https://doi.org/10.17605/OSF.IO/VC4R3)?"
  [Questions]

phase Analysis
  about "How will we measure the reliability and cost of each additional extraction task?"
  [Pilot Sampling Extraction Comparison]

phase Interpretation
  about "Where do errors arise, and which improvements justify their cost?"
  [Implications]

must stages in order [Questions Pilot Sampling Extraction Comparison Implications]
