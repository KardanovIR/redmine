# Personal Access Tokens for the Redmine REST API

Implementation of the required core of [Redmine #43881](https://www.redmine.org/issues/43881)
("Strengthen API authentication"), built on the `6.1.2` tag. Planning artifacts:
`PAT_REQUIREMENTS.md` (ticket + maintainer-feedback analysis), `PAT_PLAN.md`
(per-feature plan with the review-driven binding decisions).

## What's done

Users can create multiple named API tokens with mandatory expiration dates, see
when each was created, expires, and was last used, and revoke each one
individually — from **My account → Personal access tokens**. Tokens
authenticate REST API requests everywhere the classic API key does. The legacy
API key keeps working unchanged.

- Commit 1 — `feat(auth)`: data model (Token registry extension, hashed
  storage, expiration, last-used tracking, migrations).
- Commit 2 — `feat(auth)`: authentication path integration + the end-to-end
  test matrix.
- Commit 3 — `feat(ui)`: management UI (list / create / revoke).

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

## Deliberate decisions and their trade-offs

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

- **Scopes** — the ticket proposes reusing the OAuth2 scope mechanism;
  Redmine's `oauth_scope` plumbing makes this the cheapest next pillar.
  Deferred to keep the slice reviewable.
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
(5522 runs, 0 failures, 0 errors, 35 environment-dependent skips), RuboCop
clean on all touched files, and each commit's diff reviewed by a second
AI agent (Codex) before merge — its two findings on the UI slice (non-HTML
format bypass, first-use recording) are fixed and pinned by tests.

## Process artifacts

Built AI-first with Claude Code (Anthropic), with OpenAI Codex as an
independent reviewer of the plan and of every commit's diff. The unedited
session logs and the commit history are part of the submission, per the
challenge brief.
