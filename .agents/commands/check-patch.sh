#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
git diff --check
git diff --cached --check
python3 -B tools/verification/guidance.py
packaging/haskell/check-docs
