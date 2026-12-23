#lang sciencelogo
stage Plan by researcher from state [information = []]
  about "Use pilot estimates to choose the main sample sizes and feasible comparisons. Timestamp the protocol before sampling."

  information.registration = osf.registration
  information.pilot = study.pilot
  information.rules = study.scoring-rules
  do specify-protocol with [
    registration at information.registration
    pilot at information.pilot
    scoring-rules at information.rules
  ] into information.protocol
  study.protocol = information.protocol
end stage with state [
  information = [registration = unknown pilot = unknown rules = unknown protocol = unknown]
]
