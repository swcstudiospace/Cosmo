# Prompt template — trackplan-dispatch

Copy-paste scaffold for the GitHub SoT work packet. Fill every field from the second-uplift XML; do not invent values.

- `repo`: full remote URL
- `graph_id`: TrackPlan Graph ID
- `branch`: `bot-<nn>-<seat>/<task_id>`
- `starting_ref`: optional base
- `linear`: parent issue + sub-issue ids and URLs (from `<ISSUES>`)
- `notion`: Task / Issue / Sub-Issue URLs
- `runtime`: `cloud` or `hermes`
- `owner`: acting seat when known
- `goal`: from the uplift, not a new goal
- `paths_in_scope` / `out_of_scope`: from the ticket or ownership inference
- `acceptance` / `success_criteria`: from `ACCEPTANCE_CRITERIA`
- `ownership_path`: repo-relative path to the target checkout's ownership rules
- `receipt_path`: `.receipts/<bot-id>/<task_id>.json`
- `report_back`: PR URL, receipt, `unverified`, blockers

Append the full second-uplift XML after this packet.
