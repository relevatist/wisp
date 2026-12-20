#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RESOLVED_FILE="${ROOT_DIR}/Package.resolved"
CHECKOUTS_DIR="${ROOT_DIR}/.build/checkouts"

# Expected GitHub organizations/owners for Wisp dependencies.
# Review and update this list intentionally before accepting a new upstream owner.
ALLOWED_OWNERS=(
    "apple"
    "swift-server"
    "groue"
)

if [[ ! -f "${RESOLVED_FILE}" ]]; then
    echo "error: Package.resolved not found at ${RESOLVED_FILE}" >&2
    exit 1
fi

echo "==> Checking Package.resolved pins and upstream owners"
python3 - "${RESOLVED_FILE}" "${ALLOWED_OWNERS[@]}" <<'PY'
import json
import sys
from urllib.parse import urlparse

resolved_path = sys.argv[1]
allowed_owners = set(sys.argv[2:])

with open(resolved_path, "r", encoding="utf-8") as f:
    data = json.load(f)

pins = data.get("pins", [])
if not pins:
    print("error: no pins found in Package.resolved", file=sys.stderr)
    sys.exit(1)

errors = []
for pin in pins:
    identity = pin.get("identity", "<unknown>")
    location = pin.get("location", "")
    state = pin.get("state", {})
    revision = state.get("revision", "")
    version = state.get("version") or state.get("branch") or "<unversioned>"

    parsed = urlparse(location)
    if parsed.scheme != "https":
        errors.append(f"{identity}: non-HTTPS location ({location})")
    if len(revision) != 40:
        errors.append(f"{identity}: missing 40-char commit SHA ({revision!r})")

    path_parts = [p for p in parsed.path.split("/") if p]
    owner = path_parts[0] if path_parts else ""
    if parsed.netloc != "github.com" or owner not in allowed_owners:
        errors.append(f"{identity}: unexpected source {location} (owner={owner!r})")

    print(f"  {identity}: {version} ({revision[:12]})")

if errors:
    print("\nSupply chain check failed:", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

print(f"Verified {len(pins)} pinned packages from allowed owners: {', '.join(sorted(allowed_owners))}")
PY

echo "==> Scanning checked-out dependency manifests for binary targets, macros, and plugins"
if [[ ! -d "${CHECKOUTS_DIR}" ]]; then
    echo "warning: ${CHECKOUTS_DIR} does not exist. Run 'swift package resolve --only-use-versions-from-resolved-file' first." >&2
    exit 1
fi

manifest_issues=0
for manifest in "${CHECKOUTS_DIR}"/*/Package.swift; do
    [[ -f "${manifest}" ]] || continue
    hits="$(grep -nE '\.(binaryTarget|macro|plugin)\(' "${manifest}" || true)"
    if [[ -n "${hits}" ]]; then
        echo "error: high-risk target construct in ${manifest}:" >&2
        echo "${hits}" >&2
        manifest_issues=1
    fi
done

if [[ "${manifest_issues}" -ne 0 ]]; then
    echo "Review new binary targets, macros, or plugins before building or running tests." >&2
    exit 1
fi
echo "No binary targets, macros, or plugins found in checked-out dependencies."

if git -C "${ROOT_DIR}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    if ! git -C "${ROOT_DIR}" diff --quiet -- Package.resolved; then
        echo "==> Uncommitted Package.resolved changes (review before running swift test):"
        git -C "${ROOT_DIR}" diff -- Package.resolved
    fi
fi

echo "Dependency audit passed."
