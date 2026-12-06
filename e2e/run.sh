#!/bin/zsh
# End-to-end test on a scratch database and scratch copies of three projects (see e2e/stage_a.py for which).
# Needs: a built app (scripts/bundle.sh), Accessibility permission for the terminal, Live and TrackFlow not in use,
# and an unlocked screen (a locked Mac hides every window from the accessibility API).
# The running TrackFlow is quit for the test and relaunched afterwards.
set -e
cd "$(dirname "$0")/.."
swift build >/dev/null
swiftc -O e2e/ax.swift -o .build/e2e-ax
python3 -I e2e/stage_a.py
python3 -I e2e/stage_b.py
python3 -I e2e/stage_c.py   # English UI sweep (prints Japanese left on screen for review)
open build/TrackFlow.app
