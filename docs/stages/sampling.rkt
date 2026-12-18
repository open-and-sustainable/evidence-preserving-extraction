#lang sciencelogo
stage Sample by analysis from state [information = []]
  about "Draw the main sample and reserve a subset for field-order tests."

  information.design = study.protocol.sampling
  information.articles = news.articles
  information.sizes = study.protocol.sample-sizes
  information.pilot-ids = study.pilot.article-ids
  information.prior-ids = study.exploration.identified-article-ids
  do draw-sample with [
    articles at information.articles
    sizes at information.sizes
    pilot-ids at information.pilot-ids
    prior-ids at information.prior-ids
    design at information.design
  ] into information.sample
  study.sample = information.sample
end stage with state [
  information = [design = unknown articles = unknown sizes = unknown pilot-ids = unknown
                 prior-ids = unknown sample = unknown]
]
