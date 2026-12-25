#lang sciencelogo
to draw-pilot :articles :prior-ids
  about "Exclude prior articles. Draw 4,096 by state and year, then one random article per ordered block of 16 and again per block of four."
[
  do define-sampling as design
  output [design = design excluded = :prior-ids
          selection = "systematic random sample within strata"
          subset-order = ["state" "year" "collection" "length quartile" "random ties"]
          seed = unknown inclusion-probabilities = unknown
          full = [size = 4096 ids = unknown]
          families = [size = 256 parent = "full" block = 16 ids = unknown]
          detailed = [size = 64 parent = "families" block = 4 ids = unknown]]
]

to plan-family-runs :sample :families
  about "Screen all articles with Gemma and Qwen. Compare 18 models on 256 articles and add six intermediate levels on 64."
[
  screening = :families.[1 2]
  anchors = ["L0" "L5" "L8"]
  intermediate = ["L1" "L2" "L3" "L4" "L6" "L7"]
  output [
    context-tokens = 16384
    detection = [articles = :sample.full models = screening levels = ["L0"]
                 calls = :sample.full.size * screening.count]
    comparison = [articles = :sample.families models = :families levels = anchors
                  calls = :sample.families.size * (:families.count * anchors.count - screening.count)]
    increments = [articles = :sample.detailed models = :families levels = intermediate
                  calls = :sample.detailed.size * :families.count * intermediate.count]
  ]
]

to plan-precision-runs :sample :settings :levels
  about "Pair the same 64 articles across 60 variants at 16K and 11 at each longer window. Reuse the seven shared 16K outputs at each level."
[
  unique-settings = :settings.precision-panel.count - :settings.shared-at-16k
  output [articles = :sample.detailed levels = :levels
          conditions = :settings.precision-panel
          randomization = "balance cyclic rotations of a seeded random order within checkpoint and level"
          calls = :sample.detailed.size * unique-settings * :levels.count]
]

to schedule-pilot :sample :settings
  about "Assign tasks before inference. The 104 distinct settings require at most 44,928 calls before retries and controls."
[
  do define-levels as levels
  do plan-family-runs :sample :settings.families as family
  do plan-precision-runs :sample :settings family.comparison.levels as precision
  family-calls = family.detection.calls + family.comparison.calls + family.increments.calls
  output [levels = levels cumulative = true gate-on-detection = false
          family = family precision = precision calls = family-calls + precision.calls
          single-pass = true temperature = 0 output-limit-tokens = 8192
          batch-size = 128 cache = "FP16" models-per-gpu = 1]
]

to combine-claims :runs :rules
  about "Reuse saved outputs. Add one family at a time in ten seeded orders and all their cyclic rotations."
[
  output [orders = 10 rotations = "all" unit = "article"
          family-membership = "one representative per family at 16K"
          cost-matched-triples = [formats = ["Q4_K_M" "Q8_0"] tolerance-percent = 10
                                 compare = ["three sizes" "three families"]]
          vote = "strict majority of scheduled members"
          detection = "reported direct damage"
          structured = "whole normalized claim with its links"
          no-detection = "majority explicitly empty"
          abstain = ["tie" "conflict without majority" "insufficient responses"]
          matching = :rules agreement = unknown abstentions = unknown
          outcomes-by-size = unknown aggregation-seconds = unknown]
]

to compare-precision :runs :conditions
  about "Pair articles within checkpoints. Estimate Q4 versus Q8 and explore trends per measured bit in the six five-format series."
[
  output [conditions = :conditions
          bits-per-weight = "eight times main tensor bytes divided by stored scalar parameters"
          controls = ["source weights" "tokenizer" "template" "decoding" "GPU placement"]
          deployment-only = [draft-model = ["Gemma 4 12B" "Gemma 4 31B"]
                             extra-prediction-block = ["Qwen3.5 27B"]]
          missing-settings = "leave absent" trend = ["linear" "quadratic"]
          fallback = "paired differences if fewer than three formats or an unstable fit"
          window-contrast = "Q4 minus Q8 at each larger window minus that difference at 16K"
          five-format-window-series = "Granite 4.1 8B"
          aggregation = ["within checkpoint" "equal checkpoints per release" "equal releases"]
          exploratory = true paired-articles = unknown differences = unknown
          bootstrap = [unit = "article" coverage-percent = 95 intervals = unknown]]
]

to summarize-pilot :sample :settings :runs :rules
  about "Estimate weighted flag rates, paired disagreement, variability and article costs. Keep rare outcomes and failed runs visible."
[
  do combine-claims :runs :rules as ensembles
  do compare-precision :runs :settings.precision-panel as precision
  output [article-ids = :sample.full.ids sampling = :sample.design
          probabilities = :sample.inclusion-probabilities settings = :settings
          ensembles = ensembles precision = precision
          weighting = "inverse inclusion probability"
          flag-rates = unknown disagreement = unknown variability = unknown seconds-per-article = unknown
          complete-article-coverage = unknown failures = unknown peak-memory-bytes = unknown] u [
    declared = [sampling = [text = "Rare types of damage may be absent from the pilot."]]
  ]
]
