#!/usr/bin/env bash
# build_report.sh - render docs/report.md to submission/report.docx and report.pdf
# Needs: pandoc, graphviz (dot); for PDF also weasyprint; pdfinfo (poppler-utils) for page count.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
for c in pandoc dot; do command -v "$c" >/dev/null || { echo "missing $c: sudo apt-get install -y pandoc graphviz" >&2; exit 1; }; done
mkdir -p submission
dot -Tpng -Gdpi=200 docs/diagrams/architecture.dot -o docs/diagrams/architecture.png
# docs/report.md references diagrams/architecture.png relative to docs/
pandoc docs/report.md --resource-path=docs -o submission/report.docx
echo "wrote submission/report.docx"
if command -v weasyprint >/dev/null; then
    pandoc docs/report.md --resource-path=docs --standalone --embed-resources \
        --css=docs/diagrams/report.css --metadata title="DevOps 1 End-Term Project Report" \
        -o submission/report.html
    weasyprint submission/report.html submission/report.pdf 2>/dev/null
    rm -f submission/report.html
    echo "wrote submission/report.pdf"
    command -v pdfinfo >/dev/null && pdfinfo submission/report.pdf | grep Pages
fi
