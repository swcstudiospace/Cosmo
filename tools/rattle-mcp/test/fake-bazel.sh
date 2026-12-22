#!/bin/bash
# A stand-in for Bazel in test/smoke.mjs. It records the folder and arguments of
# each call, and answers by the target's name.
if [ "$1" = "--version" ]; then echo "fake-bazel 0.0"; exit 0; fi
echo "$PWD|$*" >> "$FAKE_BAZEL_LOG"
case "$*" in
  *broken*)
    echo "INFO: Analyzed target"
    echo "error: 1 goal is open"
    echo "    goal find-returns-clause-miss"
    echo "      known.loop-i.invariant : ..."
    exit 1 ;;
  *slow*) sleep 60 & wait ;;
  *loud*)
    echo "first line"
    head -c 400000 /dev/zero | tr '\0' 'x'
    echo
    echo "last line" ;;
  "run //crates/port:port"*) cat ;;
  *) echo "INFO: Build completed successfully" ;;
esac
