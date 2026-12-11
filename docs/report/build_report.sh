#!/usr/bin/env bash
# Builds docs/REPORT.pdf from docs/report/report.html with headless Chrome.
# No extra tools: Chrome's print engine supports A4 pages, named landscape
# pages and page-number margin boxes (CSS @page), which is all the report needs.
#
# Usage: docs/report/build_report.sh
# Set CHROME to another Chromium-based browser binary if Chrome is elsewhere.
set -euo pipefail
cd "$(dirname "$0")"

CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
OUT="../REPORT.pdf"

"$CHROME" --headless=new --disable-gpu --no-pdf-header-footer \
  --print-to-pdf="$OUT" "file://$PWD/report.html" 2>/dev/null

# Count the pages: every page object in the PDF has "/Type /Page" (not "/Pages").
pages=$(python3 -c 'import re, sys; print(len(re.findall(rb"/Type\s*/Page\b(?!s)", open(sys.argv[1], "rb").read())))' "$OUT")
echo "docs/REPORT.pdf: $pages pages"
if (( pages < 10 || pages > 15 )); then
  echo "warning: the assignment asks for 10-15 pages" >&2
fi
