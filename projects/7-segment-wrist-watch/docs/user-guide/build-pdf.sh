#!/bin/sh
# Prints user-guide.html to ../user-guide.pdf with headless Google Chrome.
# Usage: ./build-pdf.sh
set -e
cd "$(dirname "$0")"
CHROME="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"
"$CHROME" --headless=new --disable-gpu --no-pdf-header-footer --virtual-time-budget=3000 \
  --print-to-pdf="$PWD/../user-guide.pdf" "file://$PWD/user-guide.html" 2>/dev/null
echo "Wrote $(cd .. && pwd)/user-guide.pdf"
