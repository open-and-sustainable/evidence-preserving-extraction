#lang sciencelogo
stage Interpret by researcher from state [information = []]
  about "Distinguish detection and attribution errors, and weigh improvements against cost."

  information.scores = study.scores
  information.changes = study.changes
  do diagnose-errors with [
    scores at information.scores
    changes at information.changes
  ] into information.diagnosis

  information.benchmark = study.benchmark
  do interpret-results with [
    diagnosis at information.diagnosis
    changes at information.changes
    benchmark at information.benchmark
  ] into information.findings
  study.findings = information.findings
end stage with state [
  information = [scores = unknown changes = unknown diagnosis = unknown
                 benchmark = unknown findings = unknown]
]
