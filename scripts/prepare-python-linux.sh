#!/usr/bin/env bash
# prepare-python-linux.sh
# Downloads a standalone Python and installs all dependencies for Linux distribution.
#
# Dependencies are read from uv.lock (via `uv export`) — pyproject.toml is the
# single source of truth. No hardcoded dependency lists.
#
# Uses python-build-standalone (https://github.com/astral-sh/python-build-standalone)
# which provides relocatable Python builds for Linux.
#
# Prerequisites:
#   - uv must be installed (https://docs.astral.sh/uv/)
#   - curl must be available
#   - git must be available (for git-based Python packages)

set -euo pipefail

# ============================================================
# Configuration
# ============================================================
PYTHON_VERSION="${PYTHON_VERSION:-$(cat "$(dirname "$0")/../backend/.python-version" | tr -d '[:space:]')}"
PBS_TAG="${PBS_TAG:-20260211}"
OUTPUT_DIR="python-embed"
ARCH="${ARCH:-$(uname -m)}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
BACKEND_DIR="$PROJECT_DIR/backend"
OUTPUT_PATH="$PROJECT_DIR/$OUTPUT_DIR"
TEMP_DIR="$(mktemp -d)"

# Map architecture names for python-build-standalone
case "$ARCH" in
  aarch64|arm64) PBS_ARCH="aarch64" ;;
  x86_64|amd64)  PBS_ARCH="x86_64" ;;
  *) echo "ERROR: Unsupported architecture: $ARCH"; exit 1 ;;
esac

PBS_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${PBS_TAG}/cpython-${PYTHON_VERSION}+${PBS_TAG}-${PBS_ARCH}-unknown-linux-gnu-install_only_stripped.tar.gz"

echo "========================================"
echo "  LTX Video - Python Environment Setup"
echo "  Platform: Linux ($ARCH)"
echo "  Python: $PYTHON_VERSION"
echo "========================================"

# ============================================================
# Step 1: Verify prerequisites
# ============================================================
echo ""
echo "Step 1: Verifying prerequisites..."

if ! command -v uv &>/dev/null; then
    echo "ERROR: uv not found. Install it: https://docs.astral.sh/uv/"
    exit 1
fi
echo "  uv: $(command -v uv)"

if ! command -v curl &>/dev/null; then
    echo "ERROR: curl not found."
    exit 1
fi
echo "  curl: $(command -v curl)"

if ! command -v git &>/dev/null; then
    echo "ERROR: git not found (needed for git-based Python packages)."
    exit 1
fi
echo "  git: $(command -v git)"

# ============================================================
# Step 2: Generate requirements.txt from uv.lock
# ============================================================
echo ""
echo "Step 2: Generating requirements.txt from uv.lock..."

REQUIREMENTS_FILE="$BACKEND_DIR/requirements-dist.txt"

# Export pinned deps, excluding the project itself.
# Running on Linux auto-excludes Windows-only deps (triton-windows, sageattention)
# via sys_platform markers in pyproject.toml.
uv export --frozen --no-hashes --no-editable --no-emit-project \
    --no-header --no-annotate \
    --project "$BACKEND_DIR" \
    > "$REQUIREMENTS_FILE"

DEP_COUNT=$(grep -c '^\S' "$REQUIREMENTS_FILE" || true)
echo "  Exported $DEP_COUNT dependencies from uv.lock"

# ============================================================
# Step 3: Prepare directories
# ============================================================
echo ""
echo "Step 3: Preparing directories..."

if [ -d "$OUTPUT_PATH" ]; then
    echo "  Removing existing $OUTPUT_DIR directory..."
    rm -rf "$OUTPUT_PATH"
fi

mkdir -p "$OUTPUT_PATH"

# ============================================================
# Step 4: Download and extract standalone Python
# ============================================================
echo ""
echo "Step 4: Downloading Python $PYTHON_VERSION standalone ($PBS_ARCH)..."
echo "  URL: $PBS_URL"

PYTHON_TAR="$TEMP_DIR/python-standalone.tar.gz"
curl -L --fail --progress-bar -o "$PYTHON_TAR" "$PBS_URL"
echo "  Downloaded Python standalone package"

# python-build-standalone extracts to a `python/` directory
echo "  Extracting..."
tar -xzf "$PYTHON_TAR" -C "$TEMP_DIR"

# Move contents from python/ into our output path
mv "$TEMP_DIR/python/"* "$OUTPUT_PATH/"
echo "  Extracted to $OUTPUT_PATH"

# Verify the Python binary exists
PYTHON_EXE="$OUTPUT_PATH/bin/python3"
if [ ! -f "$PYTHON_EXE" ]; then
    echo "ERROR: Python binary not found at $PYTHON_EXE"
    exit 1
fi

echo "  Python binary: $PYTHON_EXE"
"$PYTHON_EXE" --version

# ============================================================
# Step 5: Ensure pip is available
# ============================================================
echo ""
echo "Step 5: Setting up pip..."

# python-build-standalone install_only usually includes pip, but verify
if ! "$PYTHON_EXE" -m pip --version &>/dev/null; then
    echo "  Installing pip..."
    curl -sL https://bootstrap.pypa.io/get-pip.py -o "$TEMP_DIR/get-pip.py"
    "$PYTHON_EXE" "$TEMP_DIR/get-pip.py" --no-warn-script-location
fi
echo "  pip: $("$PYTHON_EXE" -m pip --version)"

# ============================================================
# Step 6: Install PyTorch with CUDA support
# ============================================================
echo ""
echo "Step 6: Installing PyTorch with CUDA support..."
echo "  (This may take a while — PyTorch is large)"

# Install torch with the CUDA index URL so we get GPU-enabled wheels.
# The exact torch version is taken from requirements-dist.txt.
# Extract the CUDA torch version from the requirements file (the line with +cu...)
TORCH_CUDA_LINE=$(grep '^torch==' "$REQUIREMENTS_FILE" | grep '+cu' | head -1 || true)
# Strip any trailing marker (everything from '; ' onward)
TORCH_CUDA_LINE="${TORCH_CUDA_LINE%%; *}"
TORCH_VERSION=$(echo "$TORCH_CUDA_LINE" | cut -d= -f3 | tr -d '[:space:]')
# Derive the CUDA index URL from the cuda build tag (e.g. +cu128 -> cu128), default to cu124
CUDA_SUFFIX=$(echo "$TORCH_VERSION" | grep -oP '\+cu\K[0-9]+' || echo "")
CUDA_TAG="cu${CUDA_SUFFIX:-124}"
TORCH_WHEEL_INDEX="https://download.pytorch.org/whl/${CUDA_TAG}"
if [ -n "$TORCH_VERSION" ]; then
    echo "  Installing torch==$TORCH_VERSION (CUDA $CUDA_TAG)..."
    "$PYTHON_EXE" -m pip install "torch==$TORCH_VERSION" \
        --index-url "$TORCH_WHEEL_INDEX" \
        --no-warn-script-location --quiet
else
    echo "  WARNING: Could not find CUDA torch in requirements; skipping dedicated torch install"
    TORCH_WHEEL_INDEX="https://download.pytorch.org/whl/cu124"
fi

# ============================================================
# Step 7: Install all remaining dependencies from requirements.txt
# ============================================================
echo ""
echo "Step 7: Installing remaining dependencies from requirements.txt..."
echo "  (This may take a while — ML libraries are large)"

# Use --extra-index-url so torch stays from the CUDA index if already present,
# but other packages fall back to standard PyPI.
"$PYTHON_EXE" -m pip install -r "$REQUIREMENTS_FILE" \
    --extra-index-url "$TORCH_WHEEL_INDEX" \
    --no-warn-script-location --quiet

echo "  All dependencies installed"

# ============================================================
# Step 8: Clean up
# ============================================================
echo ""
echo "Step 8: Cleaning up..."

# Remove __pycache__ and .pyc files
find "$OUTPUT_PATH" -type d -name "__pycache__" -exec rm -rf {} + 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.pyc" -delete 2>/dev/null || true

# Remove pip cache and pip itself (not needed at runtime)
rm -rf "$OUTPUT_PATH/lib/python"*/site-packages/pip 2>/dev/null || true
rm -rf "$OUTPUT_PATH/lib/python"*/site-packages/pip-*.dist-info 2>/dev/null || true
rm -rf "$OUTPUT_PATH/lib/python"*/site-packages/setuptools 2>/dev/null || true
rm -rf "$OUTPUT_PATH/lib/python"*/site-packages/setuptools-*.dist-info 2>/dev/null || true

# Remove test directories to save space
find "$OUTPUT_PATH/lib" -type d -name "tests" -exec rm -rf {} + 2>/dev/null || true
find "$OUTPUT_PATH/lib" -type d -name "test" -exec rm -rf {} + 2>/dev/null || true

# Remove files only needed for building native extensions, not at runtime.
rm -rf "$OUTPUT_PATH/include" "$OUTPUT_PATH/share" 2>/dev/null || true
find "$OUTPUT_PATH/lib" -type d -name "include" -exec rm -rf {} + 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.pyi" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.pxd" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.pyx" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.hpp" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.cpp" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.h" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.cuh" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.cu" -delete 2>/dev/null || true
find "$OUTPUT_PATH" -name "*.cmake" -delete 2>/dev/null || true

# Remove temp directory and generated requirements file
rm -rf "$TEMP_DIR"
rm -f "$REQUIREMENTS_FILE"

echo "  Cleanup complete"

# ============================================================
# Step 9: Verify installation
# ============================================================
echo ""
echo "Step 9: Verifying installation..."

"$PYTHON_EXE" -c "
import sys
print(f'  Python: {sys.version}')
try:
    import torch
    print(f'  PyTorch: {torch.__version__}')
    cuda = torch.cuda.is_available()
    print(f'  CUDA available: {cuda}')
    if cuda:
        print(f'  CUDA device: {torch.cuda.get_device_name(0)}')
except ImportError as e:
    print(f'  PyTorch import FAILED: {e}')
    sys.exit(1)
try:
    import fastapi
    print(f'  FastAPI: {fastapi.__version__}')
except ImportError as e:
    print(f'  FastAPI import FAILED: {e}')
    sys.exit(1)
try:
    import diffusers
    print(f'  Diffusers: {diffusers.__version__}')
except ImportError as e:
    print(f'  Diffusers import FAILED: {e}')
    sys.exit(1)
try:
    from ltx_pipelines import distilled
    print(f'  ltx-pipelines: OK')
except ImportError as e:
    print(f'  ltx-pipelines: FAILED - {e}')
    sys.exit(1)
"

# Calculate size
SIZE_BYTES=$(du -sb "$OUTPUT_PATH" 2>/dev/null | cut -f1 || du -sk "$OUTPUT_PATH" | awk '{print $1 * 1024}')
SIZE_GB=$(echo "scale=2; $SIZE_BYTES / 1073741824" | bc)

echo ""
echo "========================================"
echo "  Python environment ready!"
echo "  Location: $OUTPUT_PATH"
echo "  Size: ${SIZE_GB} GB"
echo "========================================"
