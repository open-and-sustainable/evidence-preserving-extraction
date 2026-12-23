#lang sciencelogo
stage Schedule by analysis from state [information = []]
  about "Draw 4,096 articles for detection, 256 of these for model comparisons and 64 of the 256 for detailed tests."

  information.articles = news.articles
  information.prior-ids = study.exploration.identified-article-ids
  do draw-pilot with [
    articles at information.articles
    prior-ids at information.prior-ids
  ] into information.sample
  study.pilot-sample = information.sample

  information.settings = study.pilot-settings
  do schedule-pilot with [
    sample at information.sample
    settings at information.settings
  ] into information.tasks
  study.pilot-tasks = information.tasks
end stage with state [
  information = [articles = unknown prior-ids = unknown sample = unknown
                 settings = unknown tasks = unknown]
]
