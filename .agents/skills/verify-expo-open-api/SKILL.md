---
name: verify-expo-open-api
description: Run the 5-phase runtime verification protocol (Launch, Doctor, Drive, Evidence, Cleanup) for expo-open-api before opening a PR or after changing routes, auth, API contracts, native plugins, or UI flows.
---

# Runtime Verification: `expo-open-api`

Execute this 5-phase verification protocol (`Launch`, `Doctor`, `Drive`, `Evidence`, `Cleanup`) before opening a PR or claiming a feature works end-to-end across **Expo SDK 58 / React Native 0.88 / Expo Router** (iOS, Android, and Web). Every phase ends on a checkable completion criterion.

The deterministic non-GUI phases are automated by the Bash 3.2-safe **Verification Harness** at [`.agents/skills/verify-expo-open-api/verify.sh`](./verify.sh), while interactive **iOS Simulator** and **Android Device Hub** checks remain manual/device-driven companions documented below.

```mermaid
flowchart LR
    L["1. Launch"] --> D["2. Doctor"]
    D --> Dr["3. Drive"]
    Dr --> E["4. Evidence"]
    E --> C["5. Cleanup"]
```

---

## Quick Start (Automated Verification Harness)

Run the full deterministic verification sequence from the repository root:

```bash
.agents/skills/verify-expo-open-api/verify.sh launch
.agents/skills/verify-expo-open-api/verify.sh doctor
.agents/skills/verify-expo-open-api/verify.sh drive all
# Inspect timestamped evidence in .verification/runs/<timestamp>/summary.md
.agents/skills/verify-expo-open-api/verify.sh cleanup
```

Targeted feature drives (boundary suites + paired smoke checks):

```bash
.agents/skills/verify-expo-open-api/verify.sh drive showcase-and-theming
.agents/skills/verify-expo-open-api/verify.sh drive auth-and-rbac
.agents/skills/verify-expo-open-api/verify.sh drive live-tasks
.agents/skills/verify-expo-open-api/verify.sh drive files-upload-and-download
.agents/skills/verify-expo-open-api/verify.sh drive observability-and-headers
```

---

## Phase 1: Launch

Initialize a timestamped evidence bundle in `.verification/runs/<UTC-timestamp>/` and detect whether `hono-open-api` is reachable locally:

```bash
.agents/skills/verify-expo-open-api/verify.sh launch
```

- **Paired mode** (`http://localhost:9999/health` returns `200 OK`): Records `MODE=paired`, saves `backend-health.json`, and enables live API contract smoke checks in Phase 3 (`http://localhost:9999` on iOS Simulator / Web, or `http://10.0.2.2:9999` on Android Emulator).
- **Hermetic mode** (backend offline): Records `MODE=hermetic` and runs the MSW v2 + `vitest-native` boundary suite, CNG prebuild, and multi-platform Metro static export (iOS, Android, Web) without requiring a live backend port.

**Done when**: `.verification/state.env` and `.verification/runs/<timestamp>/summary.md` exist and record `MODE=paired` or `MODE=hermetic`.

---

## Phase 2: Doctor (Static, Contract & Design-Token Pre-Flight)

Run all deterministic static, contract-drift, WCAG contrast, lint, and boundary test gates via the harness:

```bash
.agents/skills/verify-expo-open-api/verify.sh doctor
```

`doctor` executes and logs five gates into `.verification/runs/<timestamp>/`:

1. **Orval OpenAPI contract sync & drift check**: runs `generate:api` (or `scripts/sync-api-dump.sh` when `VERIFY_SYNC_DUMP=1`) and verifies `git diff --exit-code src/shared/api/generated`.
2. **Design tokens & WCAG contrast**: runs `node scripts/verify-design-tokens.mjs` (`>= 4.5:1` text, `>= 3.0:1` outline/UI, `--scrim`, repo-wide color hygiene).
3. **Strict TypeScript typecheck**: runs `tsc --noEmit`.
4. **Strict Biome lint & format**: runs `biome check --error-on-warnings .` (zero warnings, FSD boundaries, RN raw-text rules).
5. **Vitest boundary suite**: runs `vitest run` across all unit, contract, architecture, token, UI primitive, screen, and docs hygiene suites.

**Done when**: All five `doctor` gates exit `0` with zero generated-code drift, zero lint warnings, and zero contrast or boundary test failures.

---

## Phase 3: Drive (CNG Prebuild, Multi-Platform Export, API Smoke & Device Flows)

### 3.1 Automated Non-GUI Verification (`verify.sh drive`)

```bash
# Runs CNG prebuild, multi-platform Metro static export, and paired live API smoke checks
.agents/skills/verify-expo-open-api/verify.sh drive all
```

- **`prebuild` (`cng`)**: Runs `CI=1 expo prebuild --clean --no-install` and verifies both `ios/` and `android/` native projects synthesize cleanly.
- **`export`**: Runs `CI=1 TMPDIR="$(mktemp -d)" expo export --platform all --clear` and records the static bundle inventory in `dist/` (iOS, Android, Web).
- **`smoke`**: In `paired` mode, verifies `GET /health`, `GET /doc` (valid OpenAPI JSON), and unauthenticated `GET /api/v1/tasks` returning HTTP `401`; explicitly logged as `SKIPPED` in `hermetic` mode.
- **`<feature>`**: Runs targeted Vitest boundary suites (and live smoke checks when paired) for `showcase-and-theming`, `auth-and-rbac`, `live-tasks`, `files-upload-and-download`, or `observability-and-headers`.

### 3.2 Interactive Native Companion Verification (iOS Simulator & Android Device Hub)

`verify.sh` intentionally does not drive native simulator/emulator GUIs. Whenever a change affects native gestures, keyboards, safe areas, haptics, theme mirroring, overlays, or native plugins, perform interactive device verification alongside `verify.sh`:

- **iOS Simulator (macOS / Xcode)**:
  1. Launch the native dev client with `pnpm ios` (or `pnpm start` and press `i`) pointing `EXPO_PUBLIC_API_URL` at `http://localhost:9999` in paired mode.
  2. Walk the modified flows below, verifying safe-area edges, `FormScrollView` (`behavior="padding"`), `<PortalHost />` overlays, top-anchored toasts, and tactile haptics.
- **Android Emulator & Physical Devices (Android Device Hub)**:
  1. Start or select an AVD/device in the **Android Device Hub** sidecar pane (or `android` CLI) and set `EXPO_PUBLIC_API_URL=http://10.0.2.2:9999` (**Emulator Loopback**) for paired mode.
  2. Launch the native dev client with `pnpm android` (or `pnpm start` and press `a`), mirror the device in **Android Device Hub**, and inspect layout hierarchy and visual rendering (`android layout`, `android screen`) for keyboard ergonomics (`includeFontPadding: false`), dark-mode `--scrim` contrast, and native back/sheet dismissal.

### 3.3 Cross-Platform UI, Theme, Form & Safety Runtime Checklist

Verify these cross-cutting invariants across iOS, Android, and Web (`ADR-0014`) via the automated suites and interactive/live inspection:

1. **Zero Overlaps & Single-Header Tab Chrome**:
   - The themed `<Tabs>` header is the sole top header across `Home`, `Tasks`, `Files`, and `Showcase`; authenticated tab screens use horizontal-only `SafeAreaView` (`edges={["left", "right"]}`) with no redundant top/bottom safe-area gaps or duplicate page titles.
   - `TabsList` renders single-line horizontally scrollable tabs (`numberOfLines={1}`) without mid-word wrapping on 320–375px screens.
   - All narrow-screen rows (`ThemeSwitcher`, `ShowcaseScreen` swatches / `Switch`+`Checkbox` / `DropdownMenu` / `Popover`+`Tooltip`, `TasksScreen` status strip & filter pills, `FilesScreen` picker/upload/file rows, `LoginScreen`/`RegisterScreen`/`HomeScreen` footers) wrap or truncate cleanly without clipping.
2. **Tri-Layer Theme Sync & Bundled Typography**:
   - Switching `warm-tactile`, `editorial-slate`, and `neo-brutalist` across `light`, `dark`, and `system` updates NativeWind `vars()`, React Navigation `<ThemeProvider>` (headers, tab bar, `<Stack>`, `+not-found`), and Web `document.documentElement` CSS custom properties / `.dark` class / background color simultaneously so Radix portals inherit the active preset and OS dark mode.
   - `Quicksand` (Regular/Medium/SemiBold/Bold) and `JetBrains Mono` (Regular/Bold) hydrate during `useAppBootstrap` with graceful system-font fallback, and `Text` preserves `variant="muted"` / `variant="caption"` / `variant="label"` hierarchy inside `Card`, `Popover`, and `Alert`.
3. **Zero-Jump Forms & Auth Screens**:
   - Single-line `Input` and multiline `Textarea` hold steady focus styling (`border-outline`, preset radius & `elevation.borderWidth`, Web `outline-none`, Android `includeFontPadding: false`) with zero `useState` focus churn or vertical caret jumps.
   - `FormScrollView` applies `behavior="padding"` on iOS only (with dynamic `HeaderHeightContext` offset) and `undefined` on Android/Web; `FormMessage` reserves `min-h-5` so `onBlur` validation never shifts subsequent fields mid-tap.
   - `LoginScreen` and `RegisterScreen` run on top-anchored `useAppForm` + `FormScrollView` with keyboard `Next`/`Done` focus chaining, accessible show/hide password toggles, and `<Alert>` banners.
4. **Interactive Primitives, Overlays & Top-Anchored Toasts**:
   - `TactilePressable` compresses its offset shadow smoothly toward zero on press without outward clipping; `Slider` supports scroll-locked pan drag, accurate tap, Web pointer drag & keyboard navigation (`Arrow*`, `PageUp/Down`, `Home`, `End`, non-`NaN` `Space`/`Enter`), clamped thumb bounds, and step haptics.
   - All 6 overlay backdrops (`Dialog`, `AlertDialog`, `Sheet`, `Select`, `Popover`, `DropdownMenu`) use the mode-invariant `--scrim` token; Web `Dialog`/`AlertDialog`/`Sheet` use viewport-fixed positioning without width collapse; `Sheet` animates with bottom safe-area padding and swipe-down handle dismissal; `Select` displays `ItemText` labels with a scrollable viewport; `Tooltip` omits blocking overlays on Web; triggers/toggles guard against Web click double-fire.
   - `ToastViewport` mounts in its dedicated top safe-area portal (`TOAST_PORTAL_HOST`, `top: insets.top + 12`, `pointerEvents="box-none"`) above modals without overlapping tab bars or keyboards.
5. **Destructive Safety & Visible Error Feedback**:
   - `TasksScreen` and `FilesScreen` require `<AlertDialog>` confirmation before deleting items and render visible `<Alert>` / `<Toast>` errors on mutation, refresh, and `403 ForbiddenError` failures.

### 3.4 Core Feature Flow Verification

Consult the targeted guides in [`features/`](./features/README.md) whenever modifying a domain slice or running live/paired checks:

1. **`showcase-and-theming`** ([`features/showcase-and-theming.md`](./features/showcase-and-theming.md)) — `/(app)/showcase` & `/(app)`: tri-layer runtime switching across `warm-tactile`, `editorial-slate`, and `neo-brutalist` (`light`/`dark`/`system`), WCAG contrast tokens & `--scrim` backdrops, bundled fonts, shadow-compressing `TactilePressable`, rebuilt `Slider`, cross-platform `<PortalHost />` overlays, top-anchored `ToastProvider`, and `useAppForm` `FormControl` validation/reset.
2. **`auth-and-rbac`** ([`features/auth-and-rbac.md`](./features/auth-and-rbac.md)) — `/(auth)/login`, `/(auth)/register`, `/(app)`: Better Auth sign-in/up/out, `expo-secure-store` Bearer hydration, themed `AuthLayoutGuard`/`AppLayoutGuard` loaders & single-header `<Tabs>` chrome (`>= 44×44pt` locked `Sign out`), zero-jump auth forms, open-redirect blocking, `<Can />` RBAC, and 401 vs 403 discipline.
3. **`live-tasks`** ([`features/live-tasks.md`](./features/live-tasks.md)) — `/(app)/tasks`: streaming SSE `/api/v1/tasks/live` via `useLiveQuery`, compact wrapping status strip (`LiveQueryBadge`), skeleton loading & pull-to-refresh, `["tasks", "mutation"]` optimistic updates & anti-clobber buffering, `AlertDialog` delete confirmations, visible mutation/`403` errors, `AppState`/`NetInfo` reconnect, and MMKV persistence.
4. **`files-upload-and-download`** ([`features/files-upload-and-download.md`](./features/files-upload-and-download.md)) — `/(app)/files`: `useMobileFilePicker`, direct multipart (<= 10 MB) and 3-step presigned (<= 100 MB) uploads, 2-slot `useUploadQueue` abort/retry, shared `<Progress>` bars, visible `<Alert>` refresh/action errors, `AlertDialog` delete confirmations, 409 `FILE_PENDING` backoff, and `expo-sharing`.
5. **`observability-and-headers`** ([`features/observability-and-headers.md`](./features/observability-and-headers.md)) — all routes: outbound `X-Request-Id` and W3C `traceparent` headers, 5xx/decode `captureDefect` vs 4xx PII-redacted `recordBreadcrumb`, and `SpyObservabilityAdapter.assertNoDefects()`.

**Done when**: `verify.sh doctor`, `verify.sh drive all`, and every modified feature flow (plus interactive iOS Simulator / Android Device Hub spot-checks when UI or native code changed) pass with zero defects.

---

## Phase 4: Evidence

`verify.sh` writes timestamped evidence bundles automatically under `.verification/runs/<UTC-timestamp>/` (gitignored) and mirrors the latest report to `.verification/summary.md`:

1. Inspect `.verification/runs/<UTC-timestamp>/summary.md` and per-step `*.log` files for exact command exit codes, test counts, CNG prebuild confirmation, and Metro multi-platform export outputs (iOS, Android, Web).
2. In paired mode, confirm `backend-health.json`, `smoke-openapi.json`, and `smoke-tasks-401.*` are captured; in hermetic mode, confirm boundary test counts and `dist/` bundle outputs.
3. Confirm zero unexpected defects (`SpyObservabilityAdapter.assertNoDefects()`) and zero console/hydration errors.

**Done when**: `.verification/runs/<UTC-timestamp>/summary.md` (and `.verification/summary.md`) records concrete passing outputs for Phases 1–3.

---

## Phase 5: Cleanup

Remove all ephemeral build, native prebuild, and verification artifacts before committing without killing unrelated system processes:

```bash
.agents/skills/verify-expo-open-api/verify.sh cleanup
git status --short
```

Pass `--keep-evidence` (`verify.sh cleanup --keep-evidence`) if you want to remove `ios/`, `android/`, `dist/`, `.expo/`, and `.verification/state.env` while retaining `.verification/runs/` for review before final cleanup.

**Done when**: No untracked temporary artifacts (`ios/`, `android/`, `dist/`, `.expo/`, `.verification/`) remain and `git status` shows only intended changes.
