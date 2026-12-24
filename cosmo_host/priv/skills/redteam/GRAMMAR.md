# Shared redteam grammar

Shared grammar for the redteam pack skills: quoting, `<target>`/`<scope>`/`<mission-id>`, fallback, lifecycle, parked/resume.

- Quote target, scope, and mission identifiers back exactly as given.
- Fallback: when a backend or source is unreachable, park the item under its mission id and report the blocker; do not invent a result.
- Lifecycle: acknowledge immediately, dispatch the read, then close with the mission id and the evidence gathered.
- Parked/resume: parked work resumes under the same mission id when its blocker clears.
