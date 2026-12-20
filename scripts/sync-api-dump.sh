#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
API_DIR="${API_DIR:-$ROOT_DIR/../hono-open-api}"

if [ ! -d "$API_DIR" ]; then
  echo "Error: API_DIR does not exist: $API_DIR" >&2
  echo "Set API_DIR=/path/to/hono-open-api or clone hono-open-api as a sibling directory." >&2
  exit 1
fi

API_DIR_ABS="$(cd -- "$API_DIR" && pwd)"
API_PKG_JSON="$API_DIR_ABS/package.json"

if [ ! -f "$API_PKG_JSON" ]; then
  echo "Error: No package.json found in API_DIR: $API_DIR_ABS" >&2
  exit 1
fi

if ! node -e '
const fs = require("node:fs");
const pkg = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (!pkg.scripts || typeof pkg.scripts["openapi:dump"] !== "string") {
  process.exit(1);
}
' "$API_PKG_JSON"; then
  echo "Error: $API_PKG_JSON does not define an \"openapi:dump\" script." >&2
  echo "Update hono-open-api to a version providing port-free Contract Dump (openapi:dump)." >&2
  exit 1
fi

TARGET_SPEC="$ROOT_DIR/openapi.json"
TMP_SPEC="$(mktemp "$ROOT_DIR/.openapi-dump.XXXXXX")"
BACKUP_SPEC=""
SPEC_REPLACED=0

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ] && [ "$SPEC_REPLACED" -eq 1 ] && [ -n "$BACKUP_SPEC" ] && [ -f "$BACKUP_SPEC" ]; then
    mv -f "$BACKUP_SPEC" "$TARGET_SPEC" || true
  fi
  rm -f "$TMP_SPEC"
  if [ -n "$BACKUP_SPEC" ]; then
    rm -f "$BACKUP_SPEC"
  fi
}
trap cleanup EXIT

echo "Dumping OpenAPI contract from $API_DIR_ABS (port-free)..."
if command -v npm >/dev/null 2>&1; then
  npm --prefix "$API_DIR_ABS" run --silent openapi:dump > "$TMP_SPEC"
elif command -v pnpm >/dev/null 2>&1; then
  pnpm --dir "$API_DIR_ABS" --silent run openapi:dump > "$TMP_SPEC"
else
  echo "Error: Neither npm nor pnpm was found on PATH." >&2
  exit 1
fi

if ! node -e '
const fs = require("node:fs");
const raw = fs.readFileSync(process.argv[1], "utf8").trim();
if (!raw) {
  console.error("Error: openapi:dump produced empty output.");
  process.exit(1);
}
const parsed = JSON.parse(raw);
if (
  !parsed ||
  typeof parsed !== "object" ||
  Array.isArray(parsed) ||
  typeof parsed.openapi !== "string" ||
  parsed.openapi.trim().length === 0 ||
  !parsed.paths ||
  typeof parsed.paths !== "object" ||
  Array.isArray(parsed.paths)
) {
  console.error("Error: openapi:dump output is not a valid OpenAPI JSON document.");
  process.exit(1);
}
' "$TMP_SPEC"; then
  exit 1
fi

# Normalize permissions to 0644 instead of leaking mktemp 0600
if [ -f "$TARGET_SPEC" ]; then
  BACKUP_SPEC="$(mktemp "$ROOT_DIR/.openapi-backup.XXXXXX")"
  cp -p "$TARGET_SPEC" "$BACKUP_SPEC"
fi
chmod 0644 "$TMP_SPEC"

mv "$TMP_SPEC" "$TARGET_SPEC"
SPEC_REPLACED=1
echo "Updated $TARGET_SPEC"

echo "Regenerating Orval Effect schemas and React Query contracts..."
cd -- "$ROOT_DIR"
if [ -x "$ROOT_DIR/node_modules/.bin/orval" ]; then
  "$ROOT_DIR/node_modules/.bin/orval"
elif command -v npm >/dev/null 2>&1; then
  npm run generate:api
else
  pnpm run generate:api
fi

SPEC_REPLACED=0
echo "OK: Contract Dump sync complete."
