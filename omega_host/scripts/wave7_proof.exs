# Wave 7 proof — the live-ledger leg of candidate (a): the evidence-ref
# resolution predicate and receipt_check exercised against REAL rows in
# the Databend ledger (read-only; this script writes nothing).
#
#   PORT=4007 MIX_ENV=dev mix run scripts/wave7_proof.exs
#
# Production :4000 is a different checkout and is not touched.

alias OmegaHost.Continuum.Ledger

check = fn label, cond ->
  if cond, do: IO.puts("PASS  #{label}"), else: raise("PROOF FAILED: #{label}")
end

{:ok, receipts} = Ledger.recent_receipts_by_prefix("tele-", 8)
check.("ledger returned real receipts (#{length(receipts)})", length(receipts) >= 4)

for r <- receipts do
  ref = "ledger://receipts/" <> r["receipt_id"]
  check.("resolve_evidence #{r["receipt_id"]}", Ledger.resolve_evidence(ref) == {:ok, r["receipt_id"]})
  check.("receipt_check #{r["receipt_id"]}", match?({:ok, _}, Ledger.receipt_check(ref)))
end

check.("unknown id is unresolvable", Ledger.resolve_evidence("ledger://receipts/no-such-id-wave7") == :unresolvable)
check.("wrong scheme is unresolvable", Ledger.resolve_evidence("ledger://outcomes/x") == :unresolvable)
check.("empty ref is unresolvable", Ledger.resolve_evidence("") == :unresolvable)
check.("non-string ref is unresolvable", Ledger.resolve_evidence(123) == :unresolvable)
check.("receipt_check unknown id errors", match?({:error, _}, Ledger.receipt_check("ledger://receipts/no-such-id-wave7")))
check.("receipt_check malformed ref errors", match?({:error, _}, Ledger.receipt_check("not-a-ref")))

IO.puts("WAVE7 PROOF COMPLETE")
