# Personal Access Tokens for the Redmine REST API

Implementation of the required core of [Redmine #43881](https://www.redmine.org/issues/43881)
("Strengthen API authentication"), built on the `6.1.2` tag, plus the scoped-tokens
optional pillar. Planning artifacts: `PAT_REQUIREMENTS.md` (ticket +
maintainer-feedback analysis), `PAT_PLAN.md` (per-feature plan with the
review-driven binding decisions), `codex-review.md` (independent review of the plan).

## Disclaimer

I don't have much experience with Ruby, so this slice was built AI-first:
Claude Code (Anthropic) did the analysis, planning, and implementation, and I
deliberately compensated for my limited Ruby depth by routing the plan and
**every commit's diff** through an independent code review by OpenAI Codex
before it was allowed to land. Codex's findings — six required corrections to
the plan, a non-HTML format bypass, a first-use recording bug, a MySQL
timestamp-precision issue, a search scope-disclosure gap, scope loss on
validation errors, and an admin-scope labelling error — were each fixed and
pinned with tests. The unedited session logs are part of this repository (see
"AI workflow artifacts" below).

## Changelog

All changes live on `feature/personal-access-tokens` on top of tag `6.1.2`:

- `feat(auth)` — PAT data model: hashed (SHA-256) storage in the existing
  Token registry, mandatory future-dated expiration, throttled last-used
  tracking, two migrations, no fixture changes.
- `feat(auth)` — authentication integration: PATs accepted everywhere the
  legacy key is (header, `key=` parameter, HTTP Basic username), with the
  full end-to-end test matrix (expired/revoked/digest 401s, 2FA behavior,
  switch-user).
- `feat(ui)` — My account management page: create with one-time plaintext
  (`Cache-Control: no-store`), list with created/expires/last-used, revoke;
  login + sudo + HTML-only guards.
- `fix(auth)` — first token use stays distinguishable on second-precision
  databases (MySQL).
- `docs` — this README.
- `feat(auth)` — scoped tokens: per-token permission scopes enforced through
  the existing OAuth scope mechanism, admin scope semantics, and search
  content-type filtering (closes the same gap for scoped OAuth tokens).
- `feat(ui)` — per-section toggles on the scope form; wildcard-accept fix.
- `docs` — planning artifacts, Codex reviews, and unedited AI session logs.

## What's done

Users can create multiple named API tokens with mandatory expiration dates and
optional permission scopes, see when each was created, expires, and was last
used, and revoke each one individually — from **My account → Personal access
tokens**. Tokens authenticate REST API requests everywhere the classic API key
does. The legacy API key keeps working unchanged.

- Commit 1 — `feat(auth)`: data model (Token registry extension, hashed
  storage, expiration, last-used tracking, migrations).
- Commit 2 — `feat(auth)`: authentication path integration + the end-to-end
  test matrix.
- Commit 3 — `feat(ui)`: management UI (list / create / revoke).
- Commit 4 — `fix(auth)`: first-use tracking on second-precision databases.
- Commit 6 — `feat(auth)`: scoped tokens (optional pillar #2 of the ticket).

## How it works

- **Storage**: a new `pat` action in the existing `Token` registry — no new
  model. The token value shown to the user is 40 hex chars of secure random;
  only its SHA-256 digest is stored (`tokens.value`, widened to 64 chars). The
  plaintext exists in exactly one HTTP response (delivered with
  `Cache-Control: no-store`) and is never recoverable afterwards.
- **Lookup** (three-method contract): `Token.find_token` stays a pure lookup —
  it digests the presented key for hashed actions and compares in constant
  time; `Token.find_active_token` additionally rejects tokens past their
  expiration date and tokens of non-active users, then records usage;
  `Token.find_active_user` wraps it. Recovery/registration/2FA token flows,
  which deliberately inspect expired tokens through `find_token`, are
  untouched.
- **Authentication seam**: `User.find_by_api_key` tries the legacy `api` token
  first, then `pat`. Both controller auth paths (the `X-Redmine-API-Key`
  header / `key=` parameter branch and HTTP-Basic-with-key-as-username) already
  delegate to it, so PATs work on every path with zero controller logic
  changes — including for users with 2FA enabled, whose username/password
  Basic auth stays refused (#35001 preserved).
- **Expiration**: `expires_on` is mandatory and must be strictly in the future
  at creation. A token is valid *through* its expiration date and rejected
  starting the following day. Expired tokens show an "Expired" badge until
  `Token.destroy_expired` (the `redmine:tokens:prune` cleanup path) deletes
  them — after that they disappear from the list.
- **Last used**: reuses `updated_on` (the design accepted upstream in #43938):
  updated inside the model on successful authentication, throttled to one
  write per minute — except a token's first use, which is always recorded.
- **UI safety**: the controller requires login explicitly, requires sudo mode
  (password re-confirmation) for create and revoke, and rejects every non-HTML
  format — API-format requests bypass CSRF and sudo by design elsewhere in
  Redmine, and a non-HTML create would persist a token whose plaintext was
  never delivered.
- **Scopes** (optional pillar): a token may carry a set of permission names —
  the same set Doorkeeper registers as OAuth scopes. On authentication the
  scope flows into the existing `oauth_scope` enforcement (`allowed_to?`,
  `admin?`), with public permissions always granted, mirroring Doorkeeper's
  `default_scopes`. Unscoped tokens keep the user's full access (backward
  compatible; deny-by-default would break the "PAT as drop-in key
  replacement" story). Admin abilities and `X-Redmine-Switch-User` require
  the explicit `admin` scope. Because the cross-type search queries build
  visibility SQL without consulting `oauth_scope`, search additionally
  filters its content types by scope — this closes the same disclosure gap
  for scoped Doorkeeper OAuth tokens. Side effect worth knowing: a scoped
  token makes `authorized_by_oauth?` true, which also hides the legacy
  api_key in the users API and is exactly the intended containment.

## Trade-offs (deliberate decisions)

- **Hashed values break `Token`'s plaintext convention** for the one new
  action only. Legacy actions are untouched; the `pat` action cannot show the
  value again — that is the point.
- **No cap on tokens per user.** The existing `max_instances` mechanism
  silently deletes the oldest token — right for sessions, wrong for named
  credentials (creating token 11 would silently kill an integration). A
  visible validation-error limit is the follow-up if maintainers want one.
- **Sudo mode is on create/revoke, not on the list** — the list shows only
  metadata; digests are irreversible.
- **Legacy API keys remain plaintext, non-expiring, and fully privileged.**
  PATs are an additive improvement; the security win completes only when
  legacy keys can be disabled (a natural phase 2, out of scope here).
- **Prefer the `X-Redmine-API-Key` header over `key=`** — query parameters
  leak credentials into URLs, browser history, and access logs. `key=` still
  works for backward compatibility.
- **Locales**: `en.yml` only, matching how new strings land upstream.

## Deferred (and why)

- **Per-user/role creation gating** (asked for in the ticket thread) — a
  global admin toggle is trivial, but genuine per-role policy needs design
  (Redmine role permissions are project-membership-scoped).
- **Audit logging** — instrumentation of authentication events is the honest
  first slice; the ticket's full vision (queryable log, response status,
  export) is a feature of its own.
- **Endpoint control, CORS** — independent pillars, not required.
- **Rate limiting** — out of scope by instruction; a patch by another
  contributor is already under maintainer review in the ticket.
- **Admin visibility/revocation of other users' tokens**, automated key
  rotation (#44063), expiry notifications, admin lifetime policies.

## Known limits

- Last-used timestamps can lag real usage by up to one minute (deliberate
  write-throttling; same trade-off as upstream #43938).
- An expired token disappears from the list once the cleanup task runs; there
  is no permanent history (that's the audit-logging pillar).
- The `tokens.value` widening migration's rollback deletes PAT rows (hashes
  do not fit in 40 chars) — documented in the migration.
- No API for managing PATs themselves: deliberate, see UI safety above.

## Run & verify

```bash
# Postgres example (any supported DB works) — configure config/database.yml
bundle install
bundle exec rake generate_secret_token db:migrate
RAILS_ENV=test bundle exec rake db:migrate   # schema.rb is gitignored; test DB migrates too

# Targeted tests for this change
bundle exec rails test test/unit/token_test.rb test/unit/user_test.rb \
  test/functional/api_tokens_controller_test.rb \
  test/integration/api_test/authentication_test.rb \
  test/integration/api_test/disabled_rest_api_test.rb \
  test/integration/sudo_mode_test.rb test/integration/routing/my_test.rb

# Full suite (on macOS add: PGGSSENCMODE=disable OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES)
PARALLEL_WORKERS=8 bundle exec rake test
```

Manual check: log in → My account → sidebar "Personal access tokens" →
create a token (name + expiration) → copy the one-time value → then:

```bash
curl -H "X-Redmine-API-Key: <token>" http://localhost:3000/users/current.json
```

Verification state on this branch: full suite green at every commit
(5542 runs, 0 failures, 0 errors, 35 environment-dependent skips at the
tip), RuboCop clean on all touched files, and each commit's diff reviewed
by a second AI agent (Codex) before merge — its findings (non-HTML format
bypass, first-use recording, MySQL timestamp precision, the search scope
gap, scope loss on validation errors, admin-scope labelling) are all
fixed and pinned by tests.

## AI workflow artifacts

Built AI-first with Claude Code (Anthropic, model Claude Fable 5), with OpenAI
Codex as an independent reviewer of the plan and of every commit's diff, per
the workflow: Claude prepares a feature → full regression suite + RuboCop →
Codex reviews the diff → findings fixed and pinned with tests → human approval
→ commit. Unedited logs, as required by the brief:

- `claude-code-session-log.jsonl` (repo root) — the raw, unedited Claude Code
  session transcript (analysis, planning, implementation, all prompts and
  responses). Exported at submission time, so the very last wrap-up commits
  may extend past its final entries; the commit history covers the remainder.
- `ai-logs/codex-review-*.txt` — the raw Codex CLI transcripts for each
  pre-commit review.
- `codex-review.md` (repo root) — Codex's initial review of the plan.
