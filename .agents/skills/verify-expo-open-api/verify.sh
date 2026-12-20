#!/usr/bin/env bash
set -euo pipefail

# Bash 3.2-safe Verification Harness for expo-open-api.
# Automates deterministic non-GUI verification phases:
#   launch  - detect paired vs hermetic mode and initialize timestamped evidence bundle
#   doctor  - run contract drift, design token, typecheck, strict lint, and unit/boundary test gates
#   drive   - run CNG prebuild, multi-platform Metro export, live API smoke, or targeted feature suites
#   cleanup - remove temporary CNG, bundle, cache, and verification artifacts cleanly

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
VERIFICATION_DIR="$ROOT_DIR/.verification"
STATE_FILE="$VERIFICATION_DIR/state.env"
VERIFY_API_URL="${VERIFY_API_URL:-http://localhost:9999}"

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

write_state() {
  mkdir -p "$VERIFICATION_DIR"
  cat > "$STATE_FILE" <<EOF
RUN_ID="$RUN_ID"
RUN_DIR="$RUN_DIR"
SUMMARY_FILE="$SUMMARY_FILE"
MODE="$MODE"
VERIFY_API_URL="$VERIFY_API_URL"
EOF
}

load_or_init_state() {
  if [ -f "$STATE_FILE" ]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
  fi
  if [ -z "$RUN_ID" ] || [ -z "$RUN_DIR" ] || [ ! -d "$RUN_DIR" ]; then
    cmd_launch_internal
  fi
  if [ -z "$SUMMARY_FILE" ]; then
    SUMMARY_FILE="$RUN_DIR/summary.md"
  fi
}

sync_latest_summary() {
  if [ -f "$SUMMARY_FILE" ]; then
    cp "$SUMMARY_FILE" "$VERIFICATION_DIR/summary.md"
  fi
}

record_step() {
  local phase="$1"
  local name="$2"
  local status="$3"
  local detail="$4"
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

cmd_launch_internal() {
  mkdir -p "$VERIFICATION_DIR/runs"
  RUN_ID="$(utc_stamp)"
  RUN_DIR="$VERIFICATION_DIR/runs/$RUN_ID"
  while [ -d "$RUN_DIR" ]; do
    RUN_ID="${RUN_ID}-1"
    RUN_DIR="$VERIFICATION_DIR/runs/$RUN_ID"
  done
  mkdir -p "$RUN_DIR"
  SUMMARY_FILE="$RUN_DIR/summary.md"

  local health_file="$RUN_DIR/backend-health.json"
  if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 5 "${VERIFY_API_URL}/health" > "$health_file" 2>/dev/null; then
    MODE="paired"
    cp "$health_file" "$VERIFICATION_DIR/backend-health.json"
  else
    MODE="hermetic"
    rm -f "$health_file"
  fi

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
- **Upstream API URL**: \`$VERIFY_API_URL\`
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

cmd_launch() {
  cmd_launch_internal
}

check_contract_drift() {
  cd "$ROOT_DIR" || return $?
  if [ "${VERIFY_SYNC_DUMP:-0}" = "1" ]; then
    bash "$ROOT_DIR/scripts/sync-api-dump.sh" || return $?
  else
    run_local_bin orval || return $?
  fi
  git diff --exit-code src/shared/api/generated || return $?
}

cmd_doctor() {
  load_or_init_state
  cd "$ROOT_DIR"

  run_logged "doctor" "contract-drift" "Orval contract sync & drift check" check_contract_drift
  run_logged "doctor" "verify-tokens" "Design tokens & WCAG contrast check" node "$ROOT_DIR/scripts/verify-design-tokens.mjs"
  run_logged "doctor" "typecheck" "TypeScript typecheck (tsc --noEmit)" run_local_bin tsc --noEmit
  run_logged "doctor" "lint" "Biome strict lint (--error-on-warnings)" run_local_bin biome check --error-on-warnings .
  run_logged "doctor" "test" "Vitest boundary test suite" run_local_bin vitest run

  echo "[doctor] All deterministic pre-flight gates passed. Evidence: $SUMMARY_FILE"
}

run_prebuild_check() {
  cd "$ROOT_DIR" || return $?
  CI=1 EXPO_NO_TELEMETRY=1 run_local_bin expo prebuild --clean --no-install || return $?
  if [ ! -d "$ROOT_DIR/ios" ] || [ ! -d "$ROOT_DIR/android" ]; then
    echo "Error: expo prebuild completed without generating both ios/ and android/ directories." >&2
    return 1
  fi
  echo "Generated native projects:"
  ls -1 "$ROOT_DIR/ios" "$ROOT_DIR/android" | head -n 40
}

run_export_check() {
  cd "$ROOT_DIR" || return $?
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
  find "$ROOT_DIR/dist" -maxdepth 4 -type f | sort | head -n 60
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
  curl -fsS --max-time 10 "${VERIFY_API_URL}/doc" > "$doc_out" || return $?

  node -e '
const fs = require("node:fs");
const doc = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (!doc.openapi || !doc.paths) {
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

cmd_drive() {
  load_or_init_state
  cd "$ROOT_DIR"

  local target="${1:-all}"
  case "$target" in
    all)
      run_logged "drive" "prebuild" "CNG prebuild (expo prebuild --clean --no-install)" run_prebuild_check
      run_logged "drive" "export" "Metro multi-platform export (expo export --platform all)" run_export_check
      if [ "$MODE" = "paired" ]; then
        run_logged "drive" "smoke" "Live API contract smoke checks (${VERIFY_API_URL})" run_live_smoke_check
      else
        record_step "drive" "Live API contract smoke checks" "SKIPPED" "hermetic mode (${VERIFY_API_URL} offline)"
        echo "[drive] SKIPPED: Live API contract smoke checks (hermetic mode)"
      fi
      ;;
    prebuild|cng)
      run_logged "drive" "prebuild" "CNG prebuild (expo prebuild --clean --no-install)" run_prebuild_check
      ;;
    export)
      run_logged "drive" "export" "Metro multi-platform export (expo export --platform all)" run_export_check
      ;;
    smoke)
      if [ "$MODE" = "paired" ]; then
        run_logged "drive" "smoke" "Live API contract smoke checks (${VERIFY_API_URL})" run_live_smoke_check
      else
        record_step "drive" "Live API contract smoke checks" "SKIPPED" "hermetic mode (${VERIFY_API_URL} offline)"
        echo "[drive] SKIPPED: Live API contract smoke checks (hermetic mode)"
      fi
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

  cd "$ROOT_DIR"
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
