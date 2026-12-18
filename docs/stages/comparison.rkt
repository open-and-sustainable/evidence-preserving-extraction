#lang sciencelogo
stage Compare by analysis from state [information = []]
  about "Measure source fidelity, cost and external agreement separately."

  information.tasks = study.tasks
  information.runs = study.runs
  information.rules = study.protocol.scoring
  do score-claims with [
    tasks at information.tasks
    runs at information.runs
    rules at information.rules
  ] into information.scores
  study.scores = information.scores

  information.probabilities = study.sample.selection-probabilities
  information.comparisons = study.protocol.comparisons
  do estimate-changes with [
    scores at information.scores
    runs at information.runs
    probabilities at information.probabilities
    comparisons at information.comparisons
  ] into information.changes
  study.changes = information.changes

  information.claims = study.runs.original-claims
  information.events = noaa.events
  do compare-events with [
    claims at information.claims
    events at information.events
  ] into information.benchmark
  study.benchmark = information.benchmark
end stage with state [
  information = [tasks = unknown runs = unknown rules = unknown scores = unknown
                 probabilities = unknown comparisons = unknown changes = unknown
                 claims = unknown events = unknown benchmark = unknown]
]
