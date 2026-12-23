# Archive — the Python build

On 2026-12-23 the complete Python build of Omega Prime was shelved:
archived whole, then removed from `main`. Nothing was deleted from
history.

- **Branch:** `archive/python-build-final` — the final pre-shelving
  main, kept as a branch.
- **Tag:** `python-build-final-2026-12-23` (annotated) — the same
  commit (`8f466a30`), kept as the permanent recall point.
- **Recall (one command):**

  ```bash
  git checkout python-build-final-2026-12-23
  ```

  That checkout is the full Python build — `omega_prime/`, `sidecar/`,
  its tests, packaging (`pyproject.toml`, `requirements-lock.txt`,
  `Dockerfile`) and its CI workflows — exactly as it stood on the
  last pre-shelving main.

The shelving itself was executed by the "Omega Prime complete main
upgrade" programme; its census and plan are in the programme record.
Two estate services still run deployed copies of this code from
outside the repo (the CI runner autoscaler and the eventstream
leaf); their disposition is a separate, explicit owner decision.
