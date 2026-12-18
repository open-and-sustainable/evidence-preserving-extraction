#lang sciencelogo

to register-plan :design :prior-work
  about "Publish the design, analysis plan and prior data access on OSF."
[
  output [doi = "10.17605/OSF.IO/VC4R3" date = "2026-12-18"
          plan = :design disclosure = :prior-work]
]

to estimate-feasibility :articles :pilot-size :scoring-rules
  about "Use a fixed random pilot to estimate damage prevalence, variability and runtime."
[
  output [article-ids = unknown prevalence = unknown variability = unknown
          seconds-per-article = unknown] u [
    declared = [sampling = [text = "Rare types of damage may be absent from the pilot."]]
  ]
]

to specify-protocol :registration :pilot :scoring-rules
  about "Set sample sizes from pilot estimates, target precision and available computing time."
[
  output [registration = :registration.doi timestamp = unknown
          sample-sizes = unknown scoring = :scoring-rules
          sampling = [strata = ["outlet state" "publication year"]
                      balance = ["collection" "word count"] topic-filter = false
                      allocation = "minimum per stratum, then proportional"]
          comparisons = ["single pass" "preceding task"]
          model-settings = [family = unknown parameters = unknown quantization = unknown
                            context-tokens = unknown decoding = unknown]
          extraction-methods = ["single pass" "prompt variants" "staged extraction"
                                "evidence checks" "repeated runs" "model ensembles"]
          selected-conditions = unknown retry-rules = unknown]
]

to draw-sample :articles :sizes :pilot-ids :prior-ids :design
  about "Randomly sample without replacement after excluding pilot and known prior articles."
[
  output [design = :design articles = unknown selection-probabilities = unknown
          order-subset = unknown]
]

to prepare-tasks :articles :order-subset :protocol
  about "Pair original articles with controlled variants of the attribution wording."
[
  output [articles = :articles vary-order-for = :order-subset
          fields = ["damage" "amount" "place" "time" "reported cause" "event details"]
          field-modes = ["individual" "cumulative"]
          damage-item = ["model identifies" "supplied"]
          attribution = ["mere mention" "possible" "probable" "definite" "denied"]
          variants = unknown settings = :protocol.model-settings
          methods = :protocol.extraction-methods conditions = :protocol.selected-conditions]
]

to extract-claims :tasks :retry-rules
  about "Start each article in a fresh context and log outputs, costs and failures."
[
  output [original-claims = unknown variant-claims = unknown failures = unknown seconds = unknown
          input-tokens = unknown output-tokens = unknown peak-memory-bytes = unknown]
]

to score-claims :tasks :runs :rules
  about "Check each field, link and complete record against the article, including attribution certainty."
[
  output [field-scores = unknown record-scores = unknown omissions = unknown
          precision = unknown recall = unknown f1 = unknown false-positive-rate = unknown
          false-positives = unknown incorrect-links = unknown source-fidelity = unknown]
]

to estimate-changes :scores :runs :probabilities :comparisons
  about "Weight paired comparisons by inverse selection probability and report 95% confidence intervals."
[
  output [field-change = unknown record-change = unknown attribution-change = unknown
          cost-per-article = unknown cost-per-correct-record = unknown intervals = unknown]
]

to compare-events :claims :events
  about "Match original reports to NOAA events and retain unmatched reports."
[
  output [agreement = unknown unmatched = unknown]
]

to diagnose-errors :scores :changes
  about "Compare field and record errors, then check which attribution errors persist with supplied damage items."
[
  output [field-vs-record = unknown missed-damage = unknown persistent-link-errors = unknown]
]

to interpret-results :diagnosis :changes :benchmark
  about "Report reliability gains, costs and inconclusive comparisons for each task."
[
  output [error-sources = :diagnosis trade-offs = unknown external-agreement = :benchmark
          limitations = unknown exploratory-follow-up = unknown]
]
