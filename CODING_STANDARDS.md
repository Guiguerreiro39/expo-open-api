# Coding Standards

Human-judgement review rules for `expo-open-api` code reviews and `/interrogate` audits. These standards govern runtime correctness, state transitions, mobile ergonomics, and test fidelity that static linters (`biome.json`) and typecheckers (`tsconfig.json`) cannot enforce automatically.

Consult [GLOSSARY.md](./GLOSSARY.md) for canonical terms and [DESIGN.md](./DESIGN.md) for visual tokens.

---

## 1. Route-Param Identity Transitions

Expo Router preserves mounted screen components when navigating between sibling paths or updating query/path parameters (`useLocalSearchParams`).

- **Reset local UI and form state on identity change**: Whenever a screen or panel binds to a route parameter, entity ID, or filter key, reset derived `useState`, draft `useAppForm` values, selection state, and confirmation dialogs when that identity changes—either by keying the stateful subtree (`key={entityId}`) or synchronizing cleanly in an explicit transition handler.
- **Keep Route Façades stateless**: Files under `app/**` must remain thin re-exports (`<= 50 LOC`) with zero inline state, data fetching, or parameter parsing side effects.
- **Sanitize redirect params**: Every auth redirect param passed through `/(auth)/login` or `/(auth)/register` must pass through `sanitizeRedirect` so protocol-relative (`//`), scheme (`://`), or backslash (`\`) targets fall back safely to `/(app)`.

---

## 2. Optimistic Mutations & Offline MMKV Persistence

TanStack Query caches persist across cold launches through `KeyValueStorePort` (`react-native-mmkv` via `@tanstack/query-sync-storage-persister`).

- **Canonical mutation keys**: Assign every optimistic mutation a deterministic key prefix (for example `["tasks", "mutation", "create" | "toggle" | "update" | "delete"]`) so `MutationCache` subscribers and in-flight guards can correlate mutations across screen remounts.
- **Snapshot and rollback invariants**: Capture the prior query cache snapshot inside `onMutate` after canceling conflicting refetches, return that snapshot as mutation context, and restore it deterministically inside `onError` so failed optimistic writes never strand ghost items or corrupted flags in cache or MMKV.
- **Exclude sensitive and ephemeral state from unencrypted persistence**: `shouldDehydrateAppQuery` (`src/shared/storage/query-persister.ts`) must exclude `["auth", "session"]` and any credential-bearing or purely transient optimistic drafts so unencrypted MMKV storage never leaks PII or replays stale half-settled mutation state after restart.
- **Guard double-submissions**: Lock in-flight actions (such as auth submission, sign-out, destructive delete confirmation, and file uploads) against concurrent double-taps while pending.

---

## 3. Mutation Buffering & SSE Settlement Ordering

Realtime streams (`useLiveQuery` in `src/shared/lib/hooks/use-live-query.ts`) synchronize server snapshots concurrently with local optimistic writes.

- **Buffer snapshots while mutations are active**: Track active mutations by key prefix (`["tasks", "mutation"]`). While `queryClient.isMutating({ mutationKey }) > 0`, hold incoming SSE `init`/`update` snapshots in `bufferedSnapshotRef` rather than overwriting optimistic cache entries.
- **Flush in a microtask only after settlement**: Schedule buffered snapshot flushes with `queueMicrotask` only when `isMutating === 0`, re-checking `isMutating === 0` inside the microtask so back-to-back mutations do not flush prematurely before `onSuccess` ID swaps finish.
- **Anti-clobber merge invariants**: When flushing a buffered SSE snapshot, reconcile against the settled local mutation window (`locallyCreatedRef`, `locallyUpdatedRef`, `locallyDeletedRef`):
  - Filter out locally deleted IDs so removed rows never reappear on a slightly stale snapshot.
  - Overlay locally updated payloads onto matching IDs so confirmed field edits never revert.
  - Preserve newly created server items not yet present in the buffered snapshot without creating duplicate IDs.
- **Mobile lifecycle discipline**: Always authenticate SSE streams via `Authorization: Bearer` headers (never `?token=` query params), abort streams on `AppState` background/inactive transitions, reconnect on `NetInfo` recovery, and halt retries on non-retryable `4xx` responses (except `429`).

---

## 4. Native Keyboard, Focus & Sheet/Modal Ergonomics

Mobile and Web surfaces share a single React Native component tree and must behave predictably across iOS, Android, and React Native Web.

- **Keyboard-safe forms**: Wrap interactive form screens in `FormScrollView` (`src/shared/ui/form-scroll-view.tsx`) using iOS-only `behavior="padding"` with header-height offset, `undefined` on Android/Web, `keyboardShouldPersistTaps="handled"`, and `keyboardDismissMode="on-drag"`. Reserve stable message height (`min-h-5`) in `FormMessage` so validation errors never cause vertical layout jumps mid-tap.
- **Single overlay anchor & mode-invariant scrim**: Mount `<PortalHost />` once at the `Composition Root` (`src/app/root-layout.tsx`) alongside the dedicated top-anchored `ToastViewport` portal (`TOAST_PORTAL_HOST`). Every modal, `Dialog`, `AlertDialog`, `Sheet`, `Select`, `Popover`, and `DropdownMenu` backdrop must use the mode-invariant `--scrim` (`Overlay Scrim`) token so backdrops remain dim and legible in both light and dark modes.
- **Sheet & modal focus, safe areas, and dismissal**:
  - Bottom `Sheet` components must respect bottom safe-area insets, support swipe-down/backdrop dismissal, and avoid collapsing width on React Native Web.
  - Keep focus and keyboard chains (`returnKeyType`, `onSubmitEditing`, `blurOnSubmit`) coherent across fields and restore focus cleanly when overlays close.
  - Gate destructive mutations (such as task or file deletion) behind an explicit `<AlertDialog>` confirmation rather than deleting on a single tap.
- **Touch targets, tactile feedback & narrow screens**: Keep interactive controls at `>= 44×44pt` hit areas, use `TactilePressable` with non-clipping shadow compression and `expo-haptics` where tactile elevation applies, guard Web pointer/press handlers against click double-fire, and verify rows wrap or truncate cleanly on 320–375px viewports.

---

## 5. Contract Error Taxonomy & Zero-Mock Testing Discipline

Error classification and boundary test isolation are non-negotiable invariants across every feature slice.

- **Typed contracts, zero swallowed errors**: Bind every API operation through `defineContract` (`src/shared/api/contracts.ts`) paired with generated Orval Effect schemas (`src/shared/api/generated/`), and branch exhaustively in UI with `matchEffect`. Never swallow caught errors into silent empty states or untracked `console.log` calls.
- **Defect vs Breadcrumb classification**: Route errors through `recordErrorOrDefect` (`ObservabilityPort`):
  - **Expected `4xx` domain errors** (`400`, `403`, `404`, `408`, `409`, `413`, `422`, `429`) record as PII-redacted `Breadcrumb`s and render actionable UI feedback (`422` via `applyServerValidationErrors`, `403 ForbiddenError` in place without logging the user out).
  - **`401 UnauthorizedError`** wipes `cachedBearerToken`, `CredentialStorePort`, and `QueryClient` session caches, clears user telemetry context, and redirects to `/(auth)/login`.
  - **Unexpected failures** (`500`, `503`, `UnknownError`, `SchemaDecodeError`, uncaught React errors) report as `Defect`s via `captureDefect` / `captureReactError`.
- **Zero internal module mocking**: Never call `vi.mock()` or `jest.mock()` anywhere under `src/`. Exercise the real `Composition Root` via `renderWithProviders` (`src/test/render.tsx`) with MSW v2 (`onUnhandledRequest: "error"`), `MockEventSource`, `MockXMLHttpRequest`, and pure-JS adapters in `src/test/mocks/adapters/`.
- **Assert zero leaked defects**: Happy-path and expected-`4xx` behavioral tests must assert `observability.assertNoDefects()` so hidden schema drift or unhandled `5xx` errors fail tests immediately.
