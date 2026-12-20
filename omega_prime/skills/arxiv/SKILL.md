---
name: arxiv
description: Search arXiv papers by keyword, author, category or ID via the free API.
bots: [bot-00-omega-prime]
---
<skill name="arxiv" version="1">
# arXiv Research

## L1 — Summary

Search and retrieve academic papers from arXiv through its free REST API —
no key, no dependencies, just `curl`. The API returns Atom XML; parse it
into readable rows (id, title, authors, date, categories, abstract, PDF
link) instead of dumping raw XML on the user.

Ported from Hermes Agent's `arxiv` skill (MIT, © 2025 Nous Research).

## Quick reference

| Action | Command |
|---|---|
| Search | `curl "https://export.arxiv.org/api/query?search_query=all:QUERY&max_results=5"` |
| One paper | `curl "https://export.arxiv.org/api/query?id_list=2402.03300"` |
| Abstract page | fetch `https://arxiv.org/abs/<id>` |
| Full paper | fetch `https://arxiv.org/pdf/<id>` |

## Query syntax

Field prefixes: `all:` (all fields), `ti:` (title), `au:` (author),
`abs:` (abstract), `cat:` (category, e.g. `cat:cs.AI`), `co:` (comment).
Operators: `+` is AND, `OR`, `ANDNOT`, quotes for exact phrases
(`ti:"chain+of+thought"`), combinable (`au:hinton+AND+cat:cs.LG`).
Sorting: `sortBy=relevance|lastUpdatedDate|submittedDate`,
`sortOrder=ascending|descending`; pagination via `start` and
`max_results`.

## Rules

- Present results as a numbered list with the arXiv id prominent — the id
  is how the user retrieves the paper later.
- Distinguish the abstract (what the paper claims) from the full text
  (what it shows); say which one a summary rests on.
- A paper's existence on arXiv is not peer review. Say so when a
  conclusion leans on a preprint.
</skill>
