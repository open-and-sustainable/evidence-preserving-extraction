# Development records and implementation changes

The completed runs in `sources/` are exploratory development evidence. Their
configuration copies, prompts, schemas, digests and reported outcomes retain
their original meanings. They do not constitute a preregistered evaluation.

The main development comparison, long-input checks, monetary pilot, attribution
pilot and causal-certainty diagnostic remain available through their configurations,
runners and manifests. Private working artifacts live in the external data store.
Local review notes may include copyrighted article passages and are excluded from
the Git release pending a rights review.
The same exclusion applies to `config/diagnostics/development-pilot-v1-observations.toml`
and `config/units-prompt-observations-v1.toml` / `v2.toml`, which contain source
passages. They remain in the working copy without being redistributed. The
historical findings exporter requires that original local observation data;
this exclusion does not affect the local-model extraction runners.

## Julia-only research implementation

Early development used Python libraries through Julia for token counting,
chat-template rendering and one date-resolution policy. The supported implementation
now uses the existing Julia `GemmaTokenCounter`, `QwenTokenCounter` and `DateReader`
modules. The older tokenizer entry points retain their callable interfaces and
delegate to these Julia implementations. The context, preparation and deployment
helpers also use those counters. No Python environment is required by the current
research project.

The recorded counter checks compare each Julia implementation with 3,222 native
prompt-token counts from saved development runs. Those are historical results,
not a new inference run made during cleanup:

- [Gemma counter check](../sources/gemma-token-counter-check-v1.toml)
- [Qwen counter check](../sources/qwen-token-counter-check-v2.toml)

The retired `date_rules = "v4"` policy used an external library and differed from
the Julia v5 policy. Its saved outputs and manifests remain historical records.
The current comparison runner rejects v4 instead of silently substituting v5.
Use a new, versioned Julia configuration for a new comparison. Frozen snapshots
are retained unchanged; historical environment files may name dependencies that
the current project no longer uses.

Strict historical execution checks also pin the original Julia version and
environment. They deliberately reject a run under a changed live environment,
including the Julia-only cleanup. The tests check archived artifact integrity
separately and confirm that this runtime mismatch is rejected; they do not relax
the production guard or claim the old runtime was reproduced. Use the original
recorded environment for an exact historical execution. The direct-impact
development runner records its actual current environment separately.

## Removed plans

The old training-corpus design and November 2 continuation checklist were removed
because they described superseded objectives and next steps. Their durable evidence,
source-selection and size-neutrality requirements are retained in `AGENTS.md` and
the versioned configurations.

Research questions and hypotheses, registration and the agreed workflow come next.
ScienceLogo descriptions and generated pages have not been created or published.
