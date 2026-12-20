#!/usr/bin/env bash
set -euo pipefail

# Bash 3.2-safe Verification Harness for expo-open-api.
# Automates deterministic non-GUI verification phases:
#   launch  - detect paired vs hermetic mode and initialize timestamped evidence bundle
#   doctor  - run contract drift, design token, typecheck, strict lint, and unit/boundary test gates
#   drive   - run CNG prebuild, multi-platform Metro export, live API smoke, or targeted feature suites
#   cleanup - remove temporary CNG, bundle, cache, and verification artifacts cleanly

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "$SCRIPT_DIR/../../.." && pwd)"
VERIFICATION_DIR="$ROOT_DIR/.verification"
STATE_FILE="$VERIFICATION_DIR/state.env"

USER_VERIFY_API_URL_SET=0
if [ "${VERIFY_API_URL+x}" = "x" ]; then
  USER_VERIFY_API_URL_SET=1
fi

normalize_url() {
  local raw="$1"
  raw="$(printf '%s' "$raw" | tr -d '\r\n')"
  while [ "${raw%/}" != "$raw" ] && [ -n "${raw%/}" ]; do
    raw="${raw%/}"
  done
  printf '%s' "$raw"
}

VERIFY_API_URL="$(normalize_url "${VERIFY_API_URL:-http://localhost:9999}")"

RUN_ID=""
RUN_DIR=""
SUMMARY_FILE=""
MODE="hermetic"

usage() {
  cat <<'EOF'
Usage:
  .agents/skills/verify-expo-open-api/verify.sh <command> [args]

Commands:
  launch                  Check upstream hono-open-api health and initialize evidence bundle
  doctor                  Run contract sync drift, verify:tokens, typecheck, lint, and test gates
  drive [feature]         Run deterministic build/export/smoke or targeted feature verification
                          Targets:
                            all (default)               CNG prebuild + multi-platform export + API smoke
                            prebuild | cng              CI=1 expo prebuild --clean --no-install
                            export                      CI=1 expo export --platform all --clear
                            smoke                       Live API smoke checks (skipped in hermetic mode)
                            showcase-and-theming        Targeted showcase, theme, token & UI tests
                            auth-and-rbac               Targeted auth, guard, schema & RBAC tests (+ smoke)
                            live-tasks                  Targeted tasks, useLiveQuery & SSE tests (+ smoke)
                            files-upload-and-download   Targeted files & transfer tests
                            observability-and-headers   Targeted observability, fetch & contract tests
  cleanup [--keep-evidence]
                          Remove temporary ios/, android/, dist/, .expo/ (and .verification/ unless --keep-evidence)
  help                    Show this usage text

Environment overrides:
  VERIFY_API_URL          Upstream hono-open-api base URL (default: http://localhost:9999)
  VERIFY_SYNC_DUMP=1      In doctor, run scripts/sync-api-dump.sh before Orval drift check
  API_DIR                 Path to sibling hono-open-api checkout when VERIFY_SYNC_DUMP=1
EOF
}

utc_now() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}

utc_stamp() {
  date -u +"%Y%m%dT%H%M%SZ"
}

sanitize_md_cell() {
  printf '%s' "$1" | tr '\r\n' '  ' | sed 's/|/\\|/g'
}

write_state() {
  mkdir -p "$VERIFICATION_DIR"
  {
    printf 'RUN_ID=%s\n' "$(printf '%s' "$RUN_ID" | tr -d '\r\n')"
    printf 'RUN_DIR=%s\n' "$(printf '%s' "$RUN_DIR" | tr -d '\r\n')"
    printf 'SUMMARY_FILE=%s\n' "$(printf '%s' "$SUMMARY_FILE" | tr -d '\r\n')"
    printf 'MODE=%s\n' "$(printf '%s' "$MODE" | tr -d '\r\n')"
    printf 'VERIFY_API_URL=%s\n' "$(normalize_url "$VERIFY_API_URL")"
  } > "$STATE_FILE"
}

read_state_file() {
  local key=""
  local value=""
  STATE_VERIFY_API_URL=""
  while IFS='=' read -r key value || [ -n "$key" ]; do
    case "$key" in
      RUN_ID) RUN_ID="$value" ;;
      RUN_DIR) RUN_DIR="$value" ;;
      SUMMARY_FILE) SUMMARY_FILE="$value" ;;
      MODE) MODE="$value" ;;
      VERIFY_API_URL) STATE_VERIFY_API_URL="$(normalize_url "$value")" ;;
      *) ;;
    esac
  done < "$STATE_FILE"
}

is_valid_health_json() {
  local file_path="$1"
  node -e '
const fs = require("node:fs");
const raw = fs.readFileSync(process.argv[1], "utf8").trim();
if (!raw) process.exit(1);
const parsed = JSON.parse(raw);
if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
  process.exit(1);
}
' "$file_path" >/dev/null 2>&1
}

probe_upstream_health() {
  local health_file="$RUN_DIR/backend-health.json"
  if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 5 "${VERIFY_API_URL}/health" > "$health_file" 2>/dev/null && is_valid_health_json "$health_file"; then
    MODE="paired"
    cp "$health_file" "$VERIFICATION_DIR/backend-health.json"
  else
    MODE="hermetic"
    rm -f "$health_file" "$VERIFICATION_DIR/backend-health.json"
  fi
}

load_or_init_state() {
  local caller_url="$VERIFY_API_URL"
  if [ -f "$STATE_FILE" ]; then
    read_state_file
  fi
  if [ -z "$RUN_ID" ] || [ -z "$RUN_DIR" ] || [ ! -d "$RUN_DIR" ]; then
    VERIFY_API_URL="$caller_url"
    cmd_launch
    return 0
  fi
  if [ -z "$SUMMARY_FILE" ]; then
    SUMMARY_FILE="$RUN_DIR/summary.md"
  fi
  if [ "$USER_VERIFY_API_URL_SET" -eq 1 ]; then
    VERIFY_API_URL="$caller_url"
    if [ "$caller_url" != "${STATE_VERIFY_API_URL:-}" ]; then
      probe_upstream_health
      write_state
    fi
  elif [ -n "${STATE_VERIFY_API_URL:-}" ]; then
    VERIFY_API_URL="$STATE_VERIFY_API_URL"
  fi
}

sync_latest_summary() {
  if [ -f "$SUMMARY_FILE" ]; then
    cp "$SUMMARY_FILE" "$VERIFICATION_DIR/summary.md"
  fi
}

record_step() {
  local phase
  local name
  local status
  local detail
  phase="$(sanitize_md_cell "$1")"
  name="$(sanitize_md_cell "$2")"
  status="$(sanitize_md_cell "$3")"
  detail="$(sanitize_md_cell "$4")"
  printf "| %s | %s | %s | %s | %s |\n" "$(utc_now)" "$phase" "$name" "$status" "$detail" >> "$SUMMARY_FILE"
  sync_latest_summary
}

run_logged() {
  local phase="$1"
  local slug="$2"
  local label="$3"
  shift 3

  local log_file="$RUN_DIR/${phase}-${slug}.log"
  echo "[$phase] $label ..."
  if "$@" > "$log_file" 2>&1; then
    record_step "$phase" "$label" "PASS" "\`${phase}-${slug}.log\`"
    echo "[$phase] PASS: $label"
    return 0
  else
    local rc=$?
    record_step "$phase" "$label" "FAIL (exit $rc)" "\`${phase}-${slug}.log\`"
    echo "[$phase] FAIL (exit $rc): $label (see $log_file)" >&2
    tail -n 40 "$log_file" >&2 || true
    return "$rc"
  fi
}

run_local_bin() {
  local bin_name="$1"
  shift
  if [ -x "$ROOT_DIR/node_modules/.bin/$bin_name" ]; then
    "$ROOT_DIR/node_modules/.bin/$bin_name" "$@"
  elif command -v npm >/dev/null 2>&1; then
    npm exec -- "$bin_name" "$@"
  else
    pnpm exec "$bin_name" "$@"
  fi
}

cmd_launch() {
  mkdir -p "$VERIFICATION_DIR/runs"
  RUN_ID="$(utc_stamp)"
  RUN_DIR="$VERIFICATION_DIR/runs/$RUN_ID"
  while [ -d "$RUN_DIR" ]; do
    RUN_ID="${RUN_ID}-1"
    RUN_DIR="$VERIFICATION_DIR/runs/$RUN_ID"
  done
  mkdir -p "$RUN_DIR"
  SUMMARY_FILE="$RUN_DIR/summary.md"

  probe_upstream_health

  local git_branch="unknown"
  local git_sha="unknown"
  if command -v git >/dev/null 2>&1; then
    git_branch="$(git -C "$ROOT_DIR" symbolic-ref --short HEAD 2>/dev/null || echo "detached")"
    git_sha="$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
  fi

  local node_ver="unknown"
  if command -v node >/dev/null 2>&1; then
    node_ver="$(node -v 2>/dev/null || echo "unknown")"
  fi

  cat > "$SUMMARY_FILE" <<EOF
# Verification Evidence Summary — \`expo-open-api\`

- **Run ID**: \`$RUN_ID\`
- **Started (UTC)**: \`$(utc_now)\`
- **Mode**: \`$MODE\`
- **Upstream API URL**: \`$(sanitize_md_cell "$VERIFY_API_URL")\`
- **Branch / Commit**: \`$git_branch\` @ \`$git_sha\`
- **Node**: \`$node_ver\`

## Automated Phase Results

| Timestamp (UTC) | Phase | Check | Result | Evidence |
| :-------------- | :---- | :---- | :----- | :------- |
EOF

  write_state
  record_step "launch" "Upstream health check (${VERIFY_API_URL}/health)" "PASS" "mode=${MODE}"
  echo "[launch] MODE=$MODE"
  echo "[launch] EVIDENCE_DIR=$RUN_DIR"
}

check_contract_drift() {
  cd -- "$ROOT_DIR" || return $?
  if [ "${VERIFY_SYNC_DUMP:-0}" = "1" ]; then
    bash "$ROOT_DIR/scripts/sync-api-dump.sh" || return $?
    git diff --exit-code openapi.json src/shared/api/generated || return $?
  else
    run_local_bin orval || return $?
    git diff --exit-code src/shared/api/generated || return $?
  fi
}

cmd_doctor() {
  load_or_init_state
  cd -- "$ROOT_DIR"

  run_logged "doctor" "contract-drift" "Orval contract sync & drift check" check_contract_drift
  run_logged "doctor" "verify-tokens" "Design tokens & WCAG contrast check" node "$ROOT_DIR/scripts/verify-design-tokens.mjs"
  run_logged "doctor" "typecheck" "TypeScript typecheck (tsc --noEmit)" run_local_bin tsc --noEmit
  run_logged "doctor" "lint" "Biome strict lint (--error-on-warnings)" run_local_bin biome check --error-on-warnings .
  run_logged "doctor" "test" "Vitest boundary test suite" run_local_bin vitest run

  echo "[doctor] All deterministic pre-flight gates passed. Evidence: $SUMMARY_FILE"
}

run_prebuild_check() {
  cd -- "$ROOT_DIR" || return $?
  CI=1 EXPO_NO_TELEMETRY=1 run_local_bin expo prebuild --clean --no-install || return $?
  if [ ! -d "$ROOT_DIR/ios" ] || [ ! -d "$ROOT_DIR/android" ]; then
    echo "Error: expo prebuild completed without generating both ios/ and android/ directories." >&2
    return 1
  fi
  echo "Generated native projects:"
  ls -1 "$ROOT_DIR/ios" "$ROOT_DIR/android" | awk 'NR <= 40'
}

run_export_check() {
  cd -- "$ROOT_DIR" || return $?
  local tmp_metro=""
  tmp_metro="$(mktemp -d "${TMPDIR:-/tmp}/expo-export-metro.XXXXXX")" || return $?
  local rc=0
  if CI=1 EXPO_NO_TELEMETRY=1 TMPDIR="$tmp_metro" run_local_bin expo export --platform all --clear; then
    rc=0
  else
    rc=$?
  fi
  rm -rf "$tmp_metro"
  if [ "$rc" -ne 0 ]; then
    return "$rc"
  fi
  if [ ! -d "$ROOT_DIR/dist" ]; then
    echo "Error: expo export completed without creating dist/." >&2
    return 1
  fi
  echo "Static bundle inventory (dist/):"
  find "$ROOT_DIR/dist" -maxdepth 4 -type f | sort | awk 'NR <= 60'
}

run_live_smoke_check() {
  if [ "$MODE" != "paired" ]; then
    echo "Hermetic mode active ($VERIFY_API_URL unreachable); skipping live API smoke checks."
    return 0
  fi

  local health_out="$RUN_DIR/smoke-health.json"
  local doc_out="$RUN_DIR/smoke-openapi.json"
  local tasks_headers="$RUN_DIR/smoke-tasks-401.headers"
  local tasks_body="$RUN_DIR/smoke-tasks-401.json"

  curl -fsS --max-time 5 "${VERIFY_API_URL}/health" > "$health_out" || return $?
  if ! is_valid_health_json "$health_out"; then
    echo "Invalid non-JSON response returned by /health" >&2
    return 1
  fi
  curl -fsS --max-time 10 "${VERIFY_API_URL}/doc" > "$doc_out" || return $?

  node -e '
const fs = require("node:fs");
const doc = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (
  !doc ||
  typeof doc !== "object" ||
  Array.isArray(doc) ||
  typeof doc.openapi !== "string" ||
  doc.openapi.trim().length === 0 ||
  !doc.paths ||
  typeof doc.paths !== "object" ||
  Array.isArray(doc.paths)
) {
  console.error("Invalid OpenAPI document returned by /doc");
  process.exit(1);
}
console.log("Verified /doc OpenAPI version:", doc.openapi, "paths:", Object.keys(doc.paths).length);
' "$doc_out" || return $?

  local status_code=""
  status_code="$(curl -sS --max-time 5 -D "$tasks_headers" -o "$tasks_body" -w "%{http_code}" "${VERIFY_API_URL}/api/v1/tasks")" || return $?
  if [ "$status_code" != "401" ]; then
    echo "Expected unauthenticated GET /api/v1/tasks to return 401, got $status_code" >&2
    return 1
  fi
  echo "Verified unauthenticated GET /api/v1/tasks returned HTTP 401."
}

drive_prebuild() {
  run_logged "drive" "prebuild" "CNG prebuild (expo prebuild --clean --no-install)" run_prebuild_check
}

drive_export() {
  run_logged "drive" "export" "Metro multi-platform export (expo export --platform all)" run_export_check
}

drive_smoke() {
  if [ "$MODE" = "paired" ]; then
    run_logged "drive" "smoke" "Live API contract smoke checks (${VERIFY_API_URL})" run_live_smoke_check
  else
    record_step "drive" "Live API contract smoke checks" "SKIPPED" "hermetic mode (${VERIFY_API_URL} offline)"
    echo "[drive] SKIPPED: Live API contract smoke checks (hermetic mode)"
  fi
}

cmd_drive() {
  load_or_init_state
  cd -- "$ROOT_DIR"

  local target="all"
  if [ "$#" -gt 0 ]; then
    target="$1"
  fi
  case "$target" in
    all)
      drive_prebuild
      drive_export
      drive_smoke
      ;;
    prebuild|cng)
      drive_prebuild
      ;;
    export)
      drive_export
      ;;
    smoke)
      drive_smoke
      ;;
    showcase-and-theming)
      run_logged "drive" "showcase-and-theming" "Feature drive: showcase-and-theming" \
        run_local_bin vitest run \
        src/features/showcase/__tests__/showcase-screen.test.tsx \
        src/test/design-tokens.test.ts \
        src/shared/ui/__tests__/theme-provider.test.tsx \
        src/shared/ui/__tests__/theme-switcher.test.tsx \
        src/shared/ui/__tests__/overlays.test.tsx \
        src/shared/ui/__tests__/toast.test.tsx
      ;;
    auth-and-rbac)
      run_logged "drive" "auth-and-rbac" "Feature drive: auth-and-rbac" \
        run_local_bin vitest run \
        src/features/auth/__tests__/auth-screens.test.tsx \
        src/features/auth/__tests__/layout-guards.test.tsx \
        src/features/auth/__tests__/schemas.test.ts \
        src/features/auth/__tests__/session.test.ts \
        src/shared/lib/__tests__/rbac.test.ts
      if [ "$MODE" = "paired" ]; then
        run_logged "drive" "auth-smoke" "Live API auth smoke check (${VERIFY_API_URL})" run_live_smoke_check
      fi
      ;;
    live-tasks)
      run_logged "drive" "live-tasks" "Feature drive: live-tasks" \
        run_local_bin vitest run \
        src/features/tasks/__tests__/tasks-screen.test.tsx \
        src/features/tasks/__tests__/tasks-model.test.ts \
        src/shared/lib/hooks/__tests__/use-live-query.test.tsx \
        src/shared/api/__tests__/sse.test.ts
      if [ "$MODE" = "paired" ]; then
        run_logged "drive" "tasks-smoke" "Live API tasks smoke check (${VERIFY_API_URL})" run_live_smoke_check
      fi
      ;;
    files-upload-and-download)
      run_logged "drive" "files-upload-and-download" "Feature drive: files-upload-and-download" \
        run_local_bin vitest run \
        src/features/files/__tests__/files-screen.test.tsx \
        src/features/files/__tests__/files-model.test.ts \
        src/features/files/__tests__/files-query.test.tsx \
        src/features/files/__tests__/expo-file-transfer-adapter.test.ts \
        src/features/files/__tests__/use-mobile-file-picker.test.tsx \
        src/features/files/__tests__/use-upload-queue.test.tsx \
        src/features/files/__tests__/upload.test.ts \
        src/features/files/__tests__/download.test.ts
      ;;
    observability-and-headers)
      run_logged "drive" "observability-and-headers" "Feature drive: observability-and-headers" \
        run_local_bin vitest run \
        src/shared/observability/__tests__/observability.test.ts \
        src/shared/api/__tests__/contracts.test.ts
      ;;
    *)
      echo "Error: Unknown drive target '$target'." >&2
      usage >&2
      exit 1
      ;;
  esac

  echo "[drive] Completed target '$target'. Evidence: $SUMMARY_FILE"
  echo "[drive] Companion interactive iOS Simulator / Android Device Hub flows are documented in .agents/skills/verify-expo-open-api/SKILL.md"
}

cmd_cleanup() {
  local keep_evidence=0
  if [ "${1:-}" = "--keep-evidence" ]; then
    keep_evidence=1
  elif [ -n "${1:-}" ]; then
    echo "Error: Unknown cleanup option '$1'." >&2
    usage >&2
    exit 1
  fi

  cd -- "$ROOT_DIR"
  rm -rf "$ROOT_DIR/ios" "$ROOT_DIR/android" "$ROOT_DIR/dist" "$ROOT_DIR/.expo"

  if [ "$keep_evidence" -eq 1 ]; then
    rm -f "$STATE_FILE"
    echo "[cleanup] Removed ios/, android/, dist/, .expo/, and state.env (kept .verification/runs/)"
  else
    rm -rf "$VERIFICATION_DIR"
    echo "[cleanup] Removed ios/, android/, dist/, .expo/, and .verification/"
  fi
}

main() {
  local subcmd="${1:-help}"
  if [ "$#" -gt 0 ]; then
    shift
  fi

  case "$subcmd" in
    launch)
      cmd_launch "$@"
      ;;
    doctor)
      cmd_doctor "$@"
      ;;
    drive)
      cmd_drive "$@"
      ;;
    cleanup)
      cmd_cleanup "$@"
      ;;
    help|-h|--help)
      usage
      ;;
    *)
      echo "Error: Unknown command '$subcmd'." >&2
      usage >&2
      exit 1
      ;;
  esac
}

main "$@"
