#lang sciencelogo

to register-plan :design :prior-work
  about "Publish the design, analysis plan and prior data access on OSF."
[
  output [doi = "10.17605/OSF.IO/VC4R3" date = "2026-12-18"
          plan = :design disclosure = :prior-work]
]

to specify-protocol :registration :pilot :scoring-rules
  about "Fix the main sample size, settings, treatment order and scoring rules before sampling."
[
  do choose-conditions :pilot.settings :pilot.complete-article-coverage :pilot.failures as selection
  do size-study :pilot.flag-rates :pilot.variability :pilot.seconds-per-article as sizes
  do define-levels as levels
  output [registration = :registration.doi timestamp = unknown
          sample-sizes = sizes scoring = :scoring-rules sampling = :pilot.sampling
          comparisons = [baselines = ["single pass" "preceding task"]
                         paired-unit = "article" conditions = selection.conditions
                         vary-with-level = ["family" "parameter count" "quantization"
                                            "context window" "decoding" "extraction method"]]
          levels = levels model-settings = selection.settings
          extraction-methods = ["single pass" "prompt variants" "staged extraction"
                                "evidence checks" "repeated runs" "model ensembles"]
          selected-conditions = selection.conditions
          exclusions = selection.excluded reasons = selection.reasons
          order = unknown retry-rules = unknown]
]

to choose-conditions :candidates :coverage :failures
  about "Choose feasible paired conditions using complete-article coverage and observed failures. Record exclusions."
[
  output [settings = [family = unknown parameters = unknown quantization = unknown
                      bits-per-weight = unknown context-tokens = unknown decoding = unknown]
          conditions = unknown excluded = unknown reasons = unknown]
]

to size-study :flag-rates :variability :seconds
  about "Use pilot variability, desired precision and computing time to set the independent sample sizes."
[
  output [main = unknown paired-subsets = unknown order-subset = unknown]
]

to draw-sample :articles :sizes :pilot-ids :prior-ids :design
  about "Randomly sample without replacement after excluding pilot and known prior articles."
[
  output [design = :design articles = unknown selection-probabilities = unknown
          order-subset = unknown]
]

to prepare-tasks :articles :order-subset :protocol
  about "Test individual fields and cumulative levels. Vary field order and attribution wording on the planned subsets."
[
  output [articles = :articles levels = :protocol.levels
          vary-order-for = :order-subset order = :protocol.order
          field-modes = ["individual" "cumulative"]
          damage-item = ["model identifies" "supplied"]
          attribution = ["mere mention" "possible" "probable" "definite" "denied"]
          variants = unknown settings = :protocol.model-settings
          methods = :protocol.extraction-methods conditions = :protocol.selected-conditions]
]

to extract-claims :tasks :retry-rules
  about "Start a fresh context per article and condition. Keep overflows and failures separate from empty responses."
[
  output [fresh-context = true truncate-article = false retry-rules = :retry-rules
          original-claims = unknown variant-claims = unknown
          status = ["claim" "empty" "abstention" "overflow" "failure"]
          failures = unknown retries = unknown model-digest = unknown
          actual-window = unknown gpu-placement = unknown
          execution = [independent-batches = "One model per GPU when both fit separately."
                       exclusive = ["Models requiring both GPUs" "Ordered comparisons" "Unverified settings"]
                       gpu = unknown overlapping-calls = unknown]
          seconds = unknown load-seconds = unknown input-tokens = unknown
          output-tokens = unknown reasoning-tokens = unknown peak-memory-bytes = unknown]
]

to score-claims :tasks :runs :rules
  about "Check quotations against the article. Score accuracy and false positives only where an independent reference establishes the answer."
[
  output [quotation-matches = unknown unverifiable-links = unknown
          reference-negatives = unknown field-scores = unknown record-scores = unknown omissions = unknown
          precision = unknown recall = unknown f1 = unknown false-positive-rate = unknown
          false-positives = unknown incorrect-links = unknown source-fidelity = unknown]
]

to estimate-changes :scores :runs :probabilities :comparisons
  about "Weight paired comparisons by inverse selection probability and report 95% confidence intervals."
[
  output [contrasts = :comparisons
          field-change = unknown record-change = unknown attribution-change = unknown
          cost-per-article = unknown cost-per-correct-record = unknown intervals = unknown]
]

to compare-events :claims :events
  about "Measure agreement with NOAA separately. Keep unmatched reports unresolved."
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
