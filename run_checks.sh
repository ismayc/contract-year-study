#!/bin/bash
# Every check in this study: unit tests, the cross-source gate, both
# implementations of the analysis, the R vs Python reconciliation gate, and
# the findings drift check. Non-zero exit on any failure. PY overrides the
# interpreter (the family orchestrator sets it to a shared venv).
#
# Both languages start from the same raw inputs: the local, gitignored pages
# in data/raw/ (harvested once by python/01*) and the hand-built files in
# data/manual/. Python parses and labels into data/, R into data/r/; neither
# reads the other's tables. Without data/raw/ (a fresh clone) the parse and
# label steps are skipped and only the committed-output checks run.
set -euo pipefail
cd "$(dirname "$0")"
PY=${PY:-../.venv/bin/python}
HAVE_RAW=0; [ -d data/raw/bbref ] && HAVE_RAW=1

echo "=== unit tests: Python (pytest) ==="
$PY -m pytest tests/python -q

echo
echo "=== unit tests: R (testthat) ==="
Rscript tests/R/run_tests.R

if [ "$HAVE_RAW" = 1 ]; then
  echo
  echo "=== parse and label from data/raw: Python ==="
  $PY python/02_parse_seasons.py
  $PY python/04_parse_bender.py | head -1
  $PY python/06_parse_players.py | head -1
  $PY python/08_parse_wikipedia.py | tail -1
  $PY python/07_label_contracts.py | tail -1
  $PY python/07_label_contracts.py --bbref-only | tail -1
  $PY python/09_validate_labels.py > /dev/null
  echo "Python labels and label validation written"

  echo
  echo "=== parse and label from data/raw: R ==="
  Rscript R/02_parse_seasons.R
  Rscript R/04_parse_bender.R
  Rscript R/06_parse_players.R
  Rscript R/08_parse_wikipedia.R
  Rscript R/07_label_contracts.R
  Rscript R/07_label_contracts.R --bbref-only
  Rscript R/09_validate_labels.R

  echo
  echo "=== cross-source gate: Basketball-Reference vs stats.nba.com (Python, then R) ==="
  $PY python/03_reconcile_sources.py | tail -1
  Rscript R/03_reconcile_sources.R | tail -1
else
  echo
  echo "=== no data/raw: parse, label, and source-gate steps skipped ==="
fi

echo
echo "=== analysis: Python ==="
$PY python/10_build_panel.py | head -1
$PY python/11_contract_effect.py > /dev/null
$PY python/10_build_panel.py --fixed-1000 | head -1
$PY python/11_contract_effect.py --tag fixed1000 > /dev/null

echo
echo "=== analysis: R ==="
Rscript R/10_build_panel.R
Rscript R/11_contract_effect.R
Rscript R/10_build_panel.R --fixed-1000
Rscript R/11_contract_effect.R --tag fixed1000

echo
echo "=== reconciliation: R vs Python ==="
$PY python/12_reconcile.py | tail -1

echo
echo "=== findings: README numbers regenerate from outputs ==="
$PY python/13_findings.py --check

echo
echo "=== diagrams: every explainer SVG rebuilds identically ==="
$PY -I python/15_diagrams.py --check | tail -1
