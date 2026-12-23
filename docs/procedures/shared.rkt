#lang sciencelogo
to define-levels
  about "Add one requirement at a time. Run each level independently on the complete article."
[
  output [
    L0 = "Detect reported direct damage that has occurred."
    L1 = "List mentions of quantities, places, times and hazards."
    L2 = "Link an amount to its damage item when the source gives one."
    L3 = "Locate the damage."
    L4 = "Date the damage."
    L5 = "Identify the reported cause. Distinguish attribution from co-occurrence."
    L6 = "Characterize the event using details in the source."
    L7 = "Identify who made the attribution."
    L8 = "Preserve uncertainty, denials and conflicting accounts."
  ]
]

to define-sampling
  about "Stratify by outlet state and publication year. Balance collection and article length."
[
  output [strata = ["outlet state" "publication year"]
          allocation = "one per stratum where possible, then proportional"
          balance = ["collection" "word-count quartile"]
          replacement = false topic-filter = false require-noaa-match = false]
]
