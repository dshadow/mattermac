#!/usr/bin/env bash
# Full pre-PR gate. Kept for existing references; the steps live in the Makefile.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec make -C "$ROOT_DIR" check
