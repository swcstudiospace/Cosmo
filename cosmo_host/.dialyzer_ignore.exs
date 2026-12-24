# No remaining findings: checkpoint.ex reads its compile-env trust
# root through a plain accessor instead of an inlinable identity call,
# so no broad count-based ignore is needed. Anything new fails CI.
[]
