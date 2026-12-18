#lang sciencelogo
stage Pilot by researcher from state [information = []]
  about "Estimate how many articles and how much computing time the study needs."

  information.articles = news.articles
  information.pilot-size = study.fixed-pilot-size
  information.rules = study.scoring-rules
  do estimate-feasibility by analysis with [
    articles at information.articles
    pilot-size at information.pilot-size
    scoring-rules at information.rules
  ] into information.pilot
  study.pilot = information.pilot
end stage with state [
  information = [articles = unknown pilot-size = unknown rules = unknown pilot = unknown]
]
