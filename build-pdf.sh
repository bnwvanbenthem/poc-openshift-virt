#!/usr/bin/env bash
# Converts a Markdown file (with Mermaid blocks and SVG images) to an A4 PDF.
#
# Usage: ./build-pdf.sh [input.md] [output.pdf]
#   default input:  poc-openshift-virtualization-landing-zone.md
#   default output: same name as the input, with .pdf
#
# Requirements: pandoc, node/npx (for mermaid-cli). Headless Chrome is taken
# from $CHROME, the system, or the Puppeteer cache (installed on first run).
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IN="$(realpath "${1:-$DIR/poc-openshift-virtualization-landing-zone.md}")"
OUT="$(realpath -m "${2:-${IN%.md}.pdf}")"
SRC_DIR="$(dirname "$IN")"
TITLE="$(grep -m1 '^# ' "$IN" | sed 's/^# //')"

for cmd in pandoc npx; do
  command -v "$cmd" >/dev/null || { echo "Missing dependency: $cmd" >&2; exit 1; }
done

find_chrome() {
  if [[ -n "${CHROME:-}" && -x "$CHROME" ]]; then echo "$CHROME"; return; fi
  for c in google-chrome chromium chromium-browser; do
    command -v "$c" >/dev/null && { command -v "$c"; return; }
  done
  find "$HOME/.cache/puppeteer" -type f -path '*/chrome-linux64/chrome' 2>/dev/null | sort -V | tail -1
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# 1. Copy the markdown and the images it references (SVG/PNG next to the .md).
cp "$IN" "$WORK/in.md"
find "$SRC_DIR" -maxdepth 1 -type f \( -name '*.svg' -o -name '*.png' -o -name '*.jpg' \) \
  -exec cp {} "$WORK/" \;

# 2. Render Mermaid blocks to PNG images (also installs Puppeteer's Chrome).
echo "Rendering Mermaid diagrams..."
(cd "$WORK" && npx -y @mermaid-js/mermaid-cli -i in.md -o out.md -e png -s 3 -b white 2>&1 \
  | grep -v 'npm notice' || true)
[[ -f "$WORK/out.md" ]] || cp "$WORK/in.md" "$WORK/out.md"

# 3. Stylesheet for the PDF.
cat > "$WORK/style.css" <<'EOF'
@page { size: A4; margin: 20mm 18mm;
  @bottom-right { content: counter(page) " / " counter(pages); font-size: 9pt; color: #666; } }
body { font-family: "DejaVu Sans", Arial, sans-serif; font-size: 10pt; line-height: 1.45; color: #222; }
h1 { font-size: 20pt; color: #00c300; margin-top: 0; }
h2 { font-size: 15pt; color: #00c300; border-bottom: 1px solid #cce8cc; padding-bottom: 3px;
     margin-top: 22pt; break-after: avoid; }
h3 { font-size: 12pt; color: #00c300; break-after: avoid; }
table { border-collapse: collapse; width: 100%; margin: 8pt 0; font-size: 9pt; }
th, td { border: 1px solid #bbb; padding: 4px 6px; vertical-align: top; text-align: left; }
th { background: #e6f9e6; }
tr { break-inside: avoid; }
img { max-width: 100%; max-height: 220mm; display: block; margin: 8pt auto; }
figure { margin: 0; break-inside: avoid; }
figcaption { display: none; }
code { font-family: "DejaVu Sans Mono", monospace; font-size: 8.5pt; background: #f3f3f3; padding: 0 2px; }
hr { border: 0; border-top: 1px solid #ddd; margin: 14pt 0; }
ul, ol { padding-left: 18pt; }
EOF

# 4. Markdown -> HTML (the document's own H1 is the title, so drop pandoc's title block).
echo "Converting Markdown to HTML..."
pandoc "$WORK/out.md" -f gfm -t html5 -s \
  --metadata title="$TITLE" -c style.css -o "$WORK/doc.html"
perl -0pi -e 's{<header id="title-block-header">.*?</header>}{}s' "$WORK/doc.html"

# 5. HTML -> PDF with headless Chrome (renders draw.io SVG labels correctly).
CHROME_BIN="$(find_chrome)"
if [[ -z "$CHROME_BIN" ]]; then
  echo "Installing headless Chrome via Puppeteer..."
  npx -y @puppeteer/browsers install chrome@stable --path "$HOME/.cache/puppeteer" >/dev/null
  CHROME_BIN="$(find_chrome)"
fi
echo "Printing PDF with $CHROME_BIN..."
"$CHROME_BIN" --headless --no-sandbox --disable-gpu --no-pdf-header-footer \
  --print-to-pdf="$OUT" "file://$WORK/doc.html" 2>/dev/null

echo "Done: $OUT"
