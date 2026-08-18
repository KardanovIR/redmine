# Personal Access Tokens for Redmine — Scope & Requirements

Source materials:

- `Redmine API authentication_.pdf` (TaxDome technical challenge, root of this repo)
- [Redmine #43881](https://www.redmine.org/issues/43881) — "Strengthen API authentication: API tokens with expiration, scopes, rate limiting and audit logging" — including all journal comments
- Related tickets: [#43938](https://www.redmine.org/issues/43938) (last-used tracking, **closed, shipped in 7.0.0**), [#35001](https://www.redmine.org/issues/35001) (2FA vs Basic auth, closed), [#44063](https://www.redmine.org/issues/44063) (API key rotation, open)

## 1. The challenge, distilled

The task is a real open ticket from Redmine's tracker. The full ticket proposes six pillars;
the challenge explicitly narrows the scope:

| Pillar | Status for this challenge |
|---|---|
| 1. Personal access tokens (PATs) | **Required core** — must be working |
| 2. Scoped permissions | Optional, counts in favor |
| 3. Rate limiting | **Out of scope** (already being worked in the ticket) |
| 4. Structured audit logging | Optional, counts in favor |
| 5. Granular endpoint control | Optional, counts in favor |
| 6. CORS configuration | Optional, counts in favor |

Constraints and deliverables:

- Branch off tag `6.1.2` (this checkout is already at that tag), open an MR from the work
  branch into the branch forked off.
- Time guideline ~2 hours: a small, defensible slice with strong artifacts beats a
  half-finished large one.
- Deliverables: the git repo/MR, unedited AI-session logs + commit history, and a README
  covering approach, what's done, what's deferred, assumptions, how to run/verify, and for
  the PAT core: how it works and the limits of the approach.
- Implementation trade-offs are ours to choose but must be defended in the README.

## 2. Why the ticket exists (problem statement)

Redmine's API authentication today is a **single, static, plaintext API key per user**:

- Web login can be protected by 2FA, but the API key bypasses it entirely — one static
  credential grants the user's full permissions forever.
- The key is stored in plaintext in the `tokens` table (`action = 'api'`,
  `max_instances: 1`, no expiration) and is viewable at any time from **My account →
  Show API key** (`app/models/token.rb`, `my_controller.rb`).
- No expiration, no revocation granularity (one key for all integrations — resetting it
  breaks everything), no last-used visibility, no scoping.

## 3. Ticket discussion — who said what, and how much weight it carries

Participants across #43881 and the directly related #43938, with their roles on
redmine.org (functional authority inferred from what they actually do on the tracker):

| Person | Formal role | Functional authority | Input |
|---|---|---|---|
| Vincent Robert | Contributor (since 2013) | Ticket author; his phase-1 patch for #43938 was accepted | Wrote the 6-pillar proposal and the phased rollout; landed last-used tracking as "a first step toward #43881" |
| Marius Bălteanu | Contributor, **Release manager** | **Core committer** — commits patches, sets target versions | On rate limiting: "why didn't you use the existing Rails 7.2 `rate_limit` API?"; committed #43938 after generalizing labels; moved token-usage logic **into the model** |
| Go Maeda | Contributor (since 2014) | **Core committer** — closed #35001, reopened #43938 over test failures | Reopened a committed patch because two functional tests failed; added UI screenshot for clarity |
| Holger Just | Contributor (since 2008) | Long-time community expert; his design review of #43938 was fully adopted | Rejected per-request DB writes (lock contention); pushed update logic into `Token` query methods; suggested reusing existing columns |
| Dennis Buehring | Community member (no role) | Feature requester | Wants token generation restricted per role ("allow/enable token generation only for specific users") |
| Marco Descher | Community member (since 2011) | Feature requester | Filed #44063 (enforceable/automated key rotation); linked an OAuth-plugin approach |
| Iurii Dremov | New contributor (registered 2026-07) | Patch author for pillar 3 | Working rate-limiting patch against trunk; iterating under Marius's guidance |

Maintainer signals that generalize beyond rate limiting (these are the revealed
preferences of the people who will judge a PAT patch):

1. **Reuse existing mechanisms over bespoke code.** Marius's first response to a working
   custom rate limiter was "why not the built-in Rails API?". In #43938 the accepted
   design reused the existing `updated_on` column instead of adding `last_used_on` —
   explicitly praised because *no migration was required*.
2. **No hot-path DB writes.** Holger Just's objection killed per-request writes;
   the accepted design skips the update unless the timestamp is >1 minute stale.
3. **Logic belongs in the model.** Marius explicitly "moved the token usage logic into
   the model" after committing; Holger suggested integrating updates into `Token` query
   methods "so other token types benefit too".
4. **The bar is: full test suite green + RuboCop clean.** Go Maeda reopened an
   already-committed patch over two functional test failures. Iurii's patch notes lead
   with test counts and RuboCop status — that's the community norm for patches.
5. **i18n labels should be generalized** for reuse across token types (Marius reworked
   Vincent's labels for exactly this reason), and UI changes are expected to be
   self-explanatory (Go Maeda attached a screenshot to document the feature).

## 4. Current state of this codebase (what we integrate with)

The API auth path is small and centralized — all relevant code:

- **Entry point**: `ApplicationController#find_current_user`
  (`app/controllers/application_controller.rb:112`). For API requests it tries, in order:
  1. API key from `key` param or `X-Redmine-API-Key` header → `User.find_by_api_key`
  2. OAuth2 bearer token via Doorkeeper (`Doorkeeper.authenticate`), which sets
     `user.oauth_scope` — permissions are then intersected with the scope inside
     `User#allowed_to?`
  3. HTTP Basic (username/password, or API key as username) — username/password is
     already refused when the user has 2FA active (that's #35001, closed — behavior we
     must preserve)
- **Token storage**: `Token` model (`app/models/token.rb`) is an extensible registry:
  `Token.add_action :api, max_instances: 1, validity_time: nil`. It already supports
  per-action instance limits, validity windows, expired-token cleanup
  (`Token.destroy_expired`), and lookup (`Token.find_active_user(action, key)`).
- **User side**: `User#api_key` lazily creates the single `api` token;
  `User.find_by_api_key` looks it up. UI lives in `MyController#show_api_key` /
  `#reset_api_key` (sudo-protected) with routes `my/api_key`.
- **Precedent for scopes**: Doorkeeper OAuth scopes already flow through
  `User#oauth_scope` into `allowed_to?` — a PAT scope implementation can reuse the same
  mechanism, exactly as the ticket suggests.
- **Version gap to trunk**: #43938 (last-used tracking via `updated_on`) is fixed in
  **7.0.0** — it is *not* in this 6.1.2 checkout. Anything we build should mirror that
  accepted design rather than invent a competing one.

Key observation: **there are no plugin hook points anywhere in this path.**
`find_current_user`, `Token`, and `User.find_by_api_key` expose no `call_hook` sites; a
plugin could only reach them by monkey-patching core classes.

## 5. Required slice — personal access tokens (adjusted for contributor feedback)

### Data model
- **Extend the existing `Token` registry with a new action** (e.g.
  `add_action :pat, max_instances: 10`) rather than building a parallel model.
  This was originally an open trade-off; the maintainer feedback tilts it decisively:
  reuse of the `Token` mechanism, minimal migration surface, and model-level logic are
  exactly what got #43938 accepted. Add only the columns PATs genuinely need
  (`name`, `expires_on`) to `tokens`; unused by other actions, but that beats a
  parallel table + duplicated lookup/cleanup logic.
- **Hashed storage**: store a SHA-256 digest in `tokens.value` (plaintext shown once at
  creation). Lookup stays a single indexed `find_by` — digest the presented key first.
  This is the one deliberate break from current `Token` semantics (legacy actions store
  plaintext); confine it to the `pat` action and defend it in the README. Per the
  ticket, expiration is mandatory for PATs.
- **Last-used tracking**: follow the *accepted* #43938 design verbatim — reuse
  `updated_on`, update it **inside the Token lookup method** (model layer, not
  controller), and **skip the write unless the timestamp is >1 minute stale**. No
  per-request DB writes (Holger Just's review), no new column (Marius's commit).
  Bonus: implementing it this way effectively backports the 7.0.0 behavior, so a future
  merge to trunk conflicts minimally.

### Authentication path
- In `find_current_user`, resolve the presented key against PATs **in addition to** the
  legacy API key (backward compatibility is explicitly phase 1 of the author's rollout).
  Applies to both the header/param path and the Basic-auth-with-key path.
- Reject expired tokens (`Token`'s existing `validity_time`/`expired?` machinery where
  possible, per-token `expires_on` otherwise).
- Preserve #35001 behavior: PAT usable as Basic-auth username; username/password still
  refused for 2FA users.

### Management UI
- "My account" section: list tokens (name, created, expires, last used), create (show
  plaintext once), revoke. Follow the existing `my/api_key` pattern:
  `require_sudo_mode`, routes in `config/routes.rb`.
- i18n: generalize labels for reuse across token types (Marius reworked #43938's labels
  for exactly this; don't hardcode PAT-specific phrasing where a token-generic label
  works). `en.yml` is the base locale.
- Admin visibility (per-user token list / revocation) is part of the upstream proposal
  but can be deferred — state it in the README if skipped.

### Tests & quality bar
- Model tests (`test/unit/`): hashing, expiration, uniqueness, throttled last-used
  update, cleanup.
- Integration/API tests (`test/integration/api_test/`): PAT authenticates via
  `X-Redmine-API-Key`, `key` param, and Basic auth; expired/revoked PAT gets 401; legacy
  key still works; 2FA user + PAT works, 2FA user + password does not.
- Functional tests for the My-account controller actions — Go Maeda reopened a
  *committed* patch over exactly this class of failure, so run the full functional suite
  for touched controllers, not just new tests.
- RuboCop clean on touched files; fixtures are global to the suite, so check for
  collateral breakage (`bundle exec rake test`).

### Optional pillars, re-ranked by ticket feedback
1. **Role-gated token creation** (new — from Dennis Buehring's comment): a permission or
   setting restricting who may create PATs. Community-requested, cheap to add on top of
   the slice, directly responsive to the ticket thread. No maintainer endorsement yet,
   so keep it small or note it as deferred.
2. **Scopes**: cheapest of the original pillars — the `oauth_scope` plumbing already
   exists and the ticket itself proposes reusing the OAuth2 scope mechanism.
3. **Audit logging**: if attempted, use `ActiveSupport::Notifications` instrumentation —
   the Marius/Iurii exchange establishes instrumentation events (e.g.
   `rate_limit.action_controller`) as the preferred hook, not ad-hoc `logger.warn`.
4. **Endpoint control / CORS**: no ticket discussion to build on; lowest priority.

### Explicit non-goals (defer, and say so in README)
- **Rate limiting** — out of scope by instruction, and actively claimed in-ticket by
  Iurii Dremov with maintainer engagement; duplicating it would collide with his patch.
- **Automated key rotation** (#44063, Marco Descher) — named multiple tokens with
  expiration are the *enabler* for rotation; the automation itself is a separate ticket.
- Admin lifetime policies, expiry notifications, per-token IP allowlists.

## 6. Decision: core, not a plugin

**Recommendation: commit the changes to Redmine core (this repo's `app/`, `lib/`,
`db/migrate/`), not to `plugins/`.**

Rationale:

1. **The task is literally a core patch.** #43881 is an open ticket *on Redmine core*,
   and the challenge asks for an MR from a work branch into the fork of `6.1.2` — i.e.
   an upstream-style contribution. The ticket's own history confirms the path: its
   phase-1 slice (#43938) was submitted as a core patch and committed to trunk by a core
   committer. A plugin would answer a different question than the one being asked.
2. **No extension points exist where the change must land.** Redmine's plugin API is
   hooks (`lib/redmine/hook.rb`), menu/permission registration, and model mixins — none
   of which cover `ApplicationController#find_current_user` or `Token`. A plugin
   implementation would have to monkey-patch the authentication path, which for
   security-critical code is fragile: load-order dependent, silently broken by core
   upgrades, and harder to test. (Marco Descher's linked OAuth-plugin issue is the
   exception that proves the rule — that work lives in `redmine_oauth` precisely because
   it extends a plugin, not core auth.)
3. **Core is already built for this extension.** `Token.add_action` is an in-core
   registry designed for new token types; Doorkeeper scope plumbing already threads
   through `User#allowed_to?`. Maintainer feedback in the ticket thread consistently
   rewards going *with* the grain of existing core mechanisms.
4. **Testability.** Core changes slot into the existing unit/functional/api_test suites
   and CI matrix — and the committers demonstrably enforce that bar (Go Maeda reopening
   #43938). Plugin tests live outside the default `rake test` run.
5. **When a plugin *would* be right** — for completeness: if we were operating a
   production Redmine we didn't want to fork, and upgrade-compatibility across releases
   outweighed clean integration. That's not this task.
