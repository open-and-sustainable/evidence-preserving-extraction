#lang sciencelogo
stage Register by researcher from state [information = []]
  about "Register the study before the main comparisons."

  information.design = study.design
  information.prior-work = study.exploration
  do register-plan with [
    design at information.design
    prior-work at information.prior-work
  ] into information.registration
  osf.registration = information.registration
end stage with state [
  information = [design = unknown prior-work = unknown registration = unknown]
]
