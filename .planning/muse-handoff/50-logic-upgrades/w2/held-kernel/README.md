# Held kernel modules: graphs and measures

The source of the two kernel modules that the W2 landing held back
(`../w2-landing-pack-MANIFEST.md`, item 8). It is kept here so that it is
on main. **It is not built, tested or proved.**

- Copied on 2026-12-30 from the working copy of the release checkout
  (`release-checkouts/Cosmo`, files last changed 2026-12-29). It carries
  the landing repairs, so its hashes differ from the manifest's staged bytes.
- Why held, as the manifest records it: `total_mass` and the measures
  weight functions need a per-element bound, and the `ln_two` pin ensures
  needs an `ln` result-bound chain. Open goals: graphs `total_mass`
  overflow; measures `fx_mul` overflow, the `ln_from_z` series loop,
  the `ln_two` pin, and the `neff_micro` / `h_micro` weight bounds.
- `BUILD.bazel` is named `BUILD.bazel.held` so that no Bazel workspace
  picks it up.

To land: move `graphs/` and `measures/` to `kernel/core/`, rename each
`BUILD.bazel.held` to `BUILD.bazel`, and close the open goals.
