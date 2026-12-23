#lang sciencelogo
stage Pilot by analysis from state [information = []]
  about "Estimate flag rates, disagreement and costs across nine extraction levels. Reuse predictions to compare ensembles."

  information.tasks = study.pilot-tasks
  information.retry-rules = study.pilot-retry-rules
  do extract-claims by model with [
    tasks at information.tasks
    retry-rules at information.retry-rules
  ] into information.runs
  study.pilot-runs = information.runs

  information.sample = study.pilot-sample
  information.settings = study.pilot-settings
  information.rules = study.scoring-rules
  do summarize-pilot with [
    sample at information.sample
    settings at information.settings
    runs at information.runs
    rules at information.rules
  ] into information.pilot
  study.pilot = information.pilot
end stage with state [
  information = [tasks = unknown retry-rules = unknown runs = unknown
                 sample = unknown settings = unknown rules = unknown pilot = unknown]
]
