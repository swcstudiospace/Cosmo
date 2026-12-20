---
name: codebase-inspection
description: Measure a codebase with pygount — LOC, language mix, code-vs-comment ratios.
bots: [bot-00-omega-prime]
---
<skill name="codebase-inspection" version="1">
# Codebase Inspection

## L1 — Summary

When the question is "how big / what shape is this repo", answer with
`pygount` measurements, not impressions: file counts, code lines, comment
lines and language shares, with dependency and build trees excluded.

Ported from Hermes Agent's `codebase-inspection` skill (MIT, © 2025
Nous Research).

## When to use

- LOC counts, language breakdowns, codebase size or composition questions
- Code-vs-comment ratios, per-file size outliers

## Procedure

1. Install if missing: `pip install pygount`.
2. Always pass `--folders-to-skip` — without it pygount crawls `.git`,
   `node_modules` and venvs and can hang for minutes:

```bash
pygount --format=summary \
  --folders-to-skip=".git,node_modules,venv,.venv,__pycache__,.cache,dist,build,.next,.tox,vendor,third_party" \
  .
```

3. Narrow with `--suffix=py` (or `py,yaml,yml`) for language-specific
   counts; use the default per-file format sorted by code lines to find
   outliers; `--format=json` for programmatic use.

## Reading the output

Columns are Language, Files, Code, Comment and share %. Pseudo-languages:
`__empty__`, `__binary__`, `__generated__`, `__duplicate__`, `__unknown__`.
Markdown counts as comment, not code — expected, not a defect. JSON counts
run conservative; use `wc -l` when an exact JSON line count matters. On a
large monorepo, target languages with `--suffix` instead of scanning
everything.
</skill>
