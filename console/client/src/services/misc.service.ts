// services/misc.service — the census's Other cluster (split by the seam map if it grows a coherent sub-domain).
// Lands: W5 (lower layers). Services are the ONLY layer that imports
// ../api and calls api.<action>(…); they return typed results with
// explicit error variants (ADR-2).
// SCAFFOLD (W3 Unit 3, ADR-2): empty-but-real. Code lands here only via
// tranche PRs; nothing imports this module yet.
export {};
