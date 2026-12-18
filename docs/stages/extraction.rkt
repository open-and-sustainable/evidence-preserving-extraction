#lang sciencelogo
stage Extract by analysis from state [information = []]
  about "Run the planned tasks on the same articles under each selected condition."

  information.articles = study.sample.articles
  information.order-subset = study.sample.order-subset
  information.protocol = study.protocol
  do prepare-tasks with [
    articles at information.articles
    order-subset at information.order-subset
    protocol at information.protocol
  ] into information.tasks
  study.tasks = information.tasks

  information.retry-rules = study.protocol.retry-rules
  do extract-claims by model with [
    tasks at information.tasks
    retry-rules at information.retry-rules
  ] into information.runs
  study.runs = information.runs
end stage with state [
  information = [articles = unknown order-subset = unknown protocol = unknown
                 tasks = unknown retry-rules = unknown runs = unknown]
]
