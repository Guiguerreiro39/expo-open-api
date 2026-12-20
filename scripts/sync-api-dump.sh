#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
API_DIR="${API_DIR:-$ROOT_DIR/../hono-open-api}"

if [ ! -d "$API_DIR" ]; then
  echo "Error: API_DIR does not exist: $API_DIR" >&2
  echo "Set API_DIR=/path/to/hono-open-api or clone hono-open-api as a sibling directory." >&2
  exit 1
fi

API_DIR_ABS="$(cd "$API_DIR" && pwd)"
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

TMP_SPEC="$(mktemp "${TMPDIR:-/tmp}/expo-open-api-dump.XXXXXX.json")"
cleanup() {
  rm -f "$TMP_SPEC"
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
if (!parsed || typeof parsed !== "object" || (!parsed.openapi && !parsed.paths)) {
  console.error("Error: openapi:dump output is not a valid OpenAPI JSON document.");
  process.exit(1);
}
' "$TMP_SPEC"; then
  exit 1
fi

mv "$TMP_SPEC" "$ROOT_DIR/openapi.json"
echo "Updated $ROOT_DIR/openapi.json"

echo "Regenerating Orval Effect schemas and React Query contracts..."
cd "$ROOT_DIR"
if [ -x "$ROOT_DIR/node_modules/.bin/orval" ]; then
  "$ROOT_DIR/node_modules/.bin/orval"
elif command -v npm >/dev/null 2>&1; then
  npm run generate:api
else
  pnpm run generate:api
fi

echo "OK: Contract Dump sync complete."
