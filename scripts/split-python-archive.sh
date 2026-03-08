#!/usr/bin/env bash
# split-python-archive.sh
# Compresses python-embed/ into a .tar.gz and splits it into parts small enough
# for GitHub Releases (<2 GB per file). Emits a manifest JSON that the Electron
# app uses to download and reassemble the archive at first launch.
#
# Output files (in release/):
#   python-embed-linux.tar.gz.part-aa   (first part, ≤ PART_SIZE_MB MB)
#   python-embed-linux.tar.gz.part-ab   (second part, if needed)
#   ...
#   python-embed-linux.manifest.json    (part list + sizes for the downloader)
#
# Usage:
#   bash scripts/split-python-archive.sh [--part-size <MB>] [--output-dir <dir>]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
PYTHON_EMBED_DIR="$PROJECT_DIR/python-embed"
OUTPUT_DIR="$PROJECT_DIR/release"

# Default part size: 1900 MB (safely under the 2 GB GitHub Releases limit)
PART_SIZE_MB=1900

while [[ $# -gt 0 ]]; do
  case "$1" in
    --part-size)
      PART_SIZE_MB="$2"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1"
      echo "Usage: $0 [--part-size <MB>] [--output-dir <dir>]"
      exit 1
      ;;
  esac
done

ARCHIVE_NAME="python-embed-linux"
ARCHIVE_PATH="$OUTPUT_DIR/${ARCHIVE_NAME}.tar.gz"
MANIFEST_PATH="$OUTPUT_DIR/${ARCHIVE_NAME}.manifest.json"

echo "========================================"
echo "  LTX Video - Linux Python Archive"
echo "========================================"
echo ""
echo "  Source:    $PYTHON_EMBED_DIR"
echo "  Output:    $OUTPUT_DIR"
echo "  Part size: ${PART_SIZE_MB} MB"
echo ""

# ============================================================
# Verify prerequisites
# ============================================================
if [ ! -d "$PYTHON_EMBED_DIR" ]; then
  echo "ERROR: python-embed directory not found at $PYTHON_EMBED_DIR"
  echo "Run prepare-python-linux.sh first."
  exit 1
fi

mkdir -p "$OUTPUT_DIR"

# ============================================================
# Step 1: Compress python-embed into a single tar.gz
# ============================================================
echo "Step 1: Compressing python-embed/ ..."
echo "  (This may take several minutes for a multi-GB environment)"

# Archive with the top-level directory named 'python-embed' so the
# Electron extractor can find it via: path.join(tempDir, 'python-embed')
tar -czf "$ARCHIVE_PATH" -C "$PROJECT_DIR" python-embed

ARCHIVE_SIZE=$(stat -c%s "$ARCHIVE_PATH" 2>/dev/null || stat -f%z "$ARCHIVE_PATH")
ARCHIVE_SIZE_MB=$(echo "scale=1; $ARCHIVE_SIZE / 1048576" | bc)
echo "  Archive size: ${ARCHIVE_SIZE_MB} MB"

# ============================================================
# Step 2: Split into parts (only if archive exceeds part size)
# ============================================================
echo ""
echo "Step 2: Splitting archive into ${PART_SIZE_MB} MB parts..."

PART_PREFIX="${ARCHIVE_PATH}.part-"
PART_SIZE_BYTES=$((PART_SIZE_MB * 1024 * 1024))

split -b "$PART_SIZE_BYTES" -a 2 --numeric-suffixes=1 --suffix-length=2 \
  "$ARCHIVE_PATH" "${PART_PREFIX}"

# Rename numeric suffixes (01, 02, ...) to letter suffixes (aa, ab, ...) to
# mirror the Windows convention and make filenames more human-readable.
# Actually keep numeric for simplicity and predictability.
PARTS=()
for part in "${PART_PREFIX}"??; do
  PARTS+=("$part")
done

PART_COUNT=${#PARTS[@]}
echo "  Created $PART_COUNT part(s)"

# Remove the combined archive — only parts will be uploaded to GitHub Releases
rm -f "$ARCHIVE_PATH"

# ============================================================
# Step 3: Generate manifest JSON
# ============================================================
echo ""
echo "Step 3: Generating manifest..."

TOTAL_SIZE=0
MANIFEST_PARTS="["
FIRST=true

for part in "${PARTS[@]}"; do
  PART_FILENAME=$(basename "$part")
  PART_SIZE=$(stat -c%s "$part" 2>/dev/null || stat -f%z "$part")
  TOTAL_SIZE=$((TOTAL_SIZE + PART_SIZE))

  if [ "$FIRST" = true ]; then
    FIRST=false
  else
    MANIFEST_PARTS+=","
  fi

  MANIFEST_PARTS+="{\"name\":\"${PART_FILENAME}\",\"size\":${PART_SIZE}}"
done

MANIFEST_PARTS+="]"

cat > "$MANIFEST_PATH" <<EOF
{
  "parts": ${MANIFEST_PARTS},
  "totalSize": ${TOTAL_SIZE}
}
EOF

TOTAL_SIZE_MB=$(echo "scale=1; $TOTAL_SIZE / 1048576" | bc)
echo "  Total size: ${TOTAL_SIZE_MB} MB across $PART_COUNT part(s)"

# ============================================================
# Summary
# ============================================================
echo ""
echo "========================================"
echo "  Done! Files ready for GitHub Release:"
echo "========================================"
for part in "${PARTS[@]}"; do
  PART_SIZE_MB_EACH=$(echo "scale=1; $(stat -c%s "$part" 2>/dev/null || stat -f%z "$part") / 1048576" | bc)
  echo "  $(basename "$part")  (${PART_SIZE_MB_EACH} MB)"
done
echo "  $(basename "$MANIFEST_PATH")"
echo ""
echo "Upload all of the above files to the GitHub Release alongside"
echo "the AppImage and python-deps-hash.txt."
