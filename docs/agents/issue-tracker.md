# Issue Tracker & GitHub CLI Guide (`Guiguerreiro39/expo-open-api`)

Use these Kora-hardened `gh` conventions for all issue, spec, and pull request operations on `Guiguerreiro39/expo-open-api`. Every command avoids deprecated classic GitHub Projects GraphQL fields and writes clean payloads without terminal truncation.

## Reading Issues & Pull Requests (`--json`)

Always pass explicit `--json` fields to `gh issue view`, `gh issue list`, `gh pr view`, and `gh pr list`. Default text views query legacy `projectCards` GraphQL edges that fail on newer GitHub schemas.

```bash
# Inspect a single issue
gh issue view <number> \
  --repo Guiguerreiro39/expo-open-api \
  --json number,title,state,labels,assignees,url,body

# List open issues with structured metadata
gh issue list \
  --repo Guiguerreiro39/expo-open-api \
  --state open \
  --limit 50 \
  --json number,title,state,labels,updatedAt,url

# Inspect a pull request
gh pr view <number> \
  --repo Guiguerreiro39/expo-open-api \
  --json number,title,state,isDraft,headRefName,baseRefName,mergeable,url,body

# List open pull requests
gh pr list \
  --repo Guiguerreiro39/expo-open-api \
  --state open \
  --json number,title,headRefName,baseRefName,state,url
```

## Exporting Specs & Issue Bodies (`--jq .body`)

Export long specs or issue descriptions to a scratch file via `--jq .body` before parsing or referencing sections. This preserves exact Markdown formatting and prevents shell escaping glitches.

```bash
gh issue view <number> \
  --repo Guiguerreiro39/expo-open-api \
  --json body \
  --jq .body > /tmp/issue-<number>.md
```

## Updating Pull Requests via REST (`gh api -X PATCH`)

Patch pull request titles and bodies through the GitHub REST API instead of `gh pr edit`, which hits deprecated GraphQL project-card mutations.

```bash
# Update title and body directly
gh api -X PATCH repos/Guiguerreiro39/expo-open-api/pulls/<number> \
  -f title="feat(ci): harden biome and agent docs" \
  -f body="$(cat /tmp/pr-body.md)"

# Or pass the body file cleanly with -F body=@<path>
gh api -X PATCH repos/Guiguerreiro39/expo-open-api/pulls/<number> \
  -f title="feat(ci): harden biome and agent docs" \
  -F body=@/tmp/pr-body.md
```

Keep PR titles aligned with Conventional Commits 1.0.0 (`feat`, `fix`, `perf`, `refactor`, `docs`, `style`, `test`, `build`, `ci`, `chore`, `revert`; lowercase subject; header <= 100 chars) so `.github/workflows/pr-title.yml` passes.

## Native Sub-Issues (`sub_issues`)

Manage parent-child spec hierarchies with GitHub's native sub-issues REST endpoints. The sub-issue payload expects the numeric database `id` (not the issue `number`) obtained from `repos/Guiguerreiro39/expo-open-api/issues/<number>`.

```bash
# List sub-issues attached to a parent spec issue
gh api repos/Guiguerreiro39/expo-open-api/issues/<parent>/sub_issues \
  --jq '.[] | {number, id, title, state}'

# Resolve a child issue's database id
CHILD_ID=$(gh api repos/Guiguerreiro39/expo-open-api/issues/<child_number> --jq .id)

# Link a child ticket to a parent spec issue
gh api -X POST repos/Guiguerreiro39/expo-open-api/issues/<parent>/sub_issues \
  -F sub_issue_id="$CHILD_ID"
```

## Blocking Dependency Links (`blocked_by`)

Track execution order between vertical tracer-bullet tickets using GitHub's native issue dependency endpoints (`blocked_by`).

```bash
# List issues blocking ticket <id>
gh api repos/Guiguerreiro39/expo-open-api/issues/<id>/dependencies/blocked_by \
  --jq '.[] | {number, id, title, state}'

# Resolve the blocker's database id
BLOCKER_ID=$(gh api repos/Guiguerreiro39/expo-open-api/issues/<blocker_number> --jq .id)

# Mark ticket <id> as blocked by <blocker_number>
gh api -X POST repos/Guiguerreiro39/expo-open-api/issues/<id>/dependencies/blocked_by \
  -F issue_id="$BLOCKER_ID"
```

## Verification Before Closing or Merging

- Verify every acceptance criterion against freshly run checks (`AGENTS.md` verification gates and [`.agents/skills/verify-expo-open-api/SKILL.md`](../../.agents/skills/verify-expo-open-api/SKILL.md)).
- Never close an issue or mark a PR ready without concrete command output proving zero Biome warnings, passing TypeScript checks, passing Vitest suites, and clean worktree status.
