#lang sciencelogo
stage Map by analysis from state [information = []]
  about "Select 93 precision and context settings from 183 GPU checks. The family comparison adds 11 distinct settings."

  information.inventory = study.gpu-checks
  do map-pilot-settings with [
    inventory at information.inventory
  ] into information.settings
  study.pilot-settings = information.settings
end stage with state [
  information = [inventory = unknown settings = unknown]
]
