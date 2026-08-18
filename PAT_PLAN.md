# PAT Implementation Plan — features, modules, and file-change map

Companion to `PAT_REQUIREMENTS.md`. Every file path and line anchor below was verified
against this working tree (tag `6.1.2`). Features F1–F3 are the **required slice**;
F4–F8 are optional pillars in priority order; F9–F10 are cross-cutting work items.

Revised 2026-08-18 after the external review in `codex-review.md`: its six required
corrections are folded into the binding decisions (items 8–13) and the affected feature
sections; F4/F6 are relabeled honestly, F7's enforcement point is redesigned, and F8 is
omitted from the plan per the review's recommendation.

## Sequencing & ownership (resolves cross-feature conflicts)

```
F0  git branch off 6.1.2 (checkout is a detached HEAD — branch before the first commit)
F1  PAT data model            ─┐
F2  auth-path verification     ├─ required slice (~2h budget) + F10 README skeleton
F3  My-account UI              ─┘
─── everything below is opt-in if time remains ───
F4  setting-gated creation    (lands its settings/_api/en.yml edits before F7)
F5  scoped tokens             (anchors rewritten onto F3's ApiTokensController)
F6  audit logging             (rebases onto F2's final find_current_user text)
F7  endpoint control          (rebases onto F4's settings-tab edits)
F8  CORS                      (fully independent, lowest priority)
F9  test-impact gates         (runs continuously, not a build step)
F10 README                    (skeleton at F1, finalized last)
```

Binding decisions (from the verification pass — these override the raw per-feature plans):

1. **F1 owns the `user.rb:553` edit.** F1 and F2 both planned the same
   `find_by_api_key` change; F2 shrinks to comments + the test matrix.
2. **Zero fixture rows in `tokens.yml`.** F1 planned two PAT fixtures; F9 showed the
   repo pattern (and the hashed design) demands runtime `Token.create!` + `plain_value`
   instead. Fixtures are global to the suite — this removes all collateral risk.
3. **Dedicated `ApiTokensController`** (F3's choice, precedent `EmailAddressesController`),
   not new `MyController` actions. F5's and F9's MyController-based anchors are rewritten
   accordingly (scope partial → `app/views/api_tokens/_scopes.html.erb`, functional tests
   → `api_tokens_controller_test.rb`).
4. **F1 exposes a token-returning lookup** (`Token.find_active_token(action, key)`) as
   the primitive under `find_by_api_key` — F5 (scope assignment) and F6 (audit payload)
   both need the matched Token, and retrofitting the seam later means rework.
5. **Shared-anchor ordering:** `settings/_api.html.erb` rows and `settings.yml` entries
   in order `rest_api_enabled → pat_creation → disabled_api_endpoints → jsonp`;
   F3 establishes the token-generic `label_token_*` en.yml namespace, F5 extends it,
   F4 then F7 append at the `setting_` anchor (~line 492).
6. **Drop the "never expires" display branch** F3 planned — expiration is mandatory
   (`validates_presence_of :expires_on`), so that branch would be unreachable dead code
   that misleads reviewers.
7. **Sudo mode on the new controller:** keep `require_sudo_mode` on `:create, :destroy`;
   `:index` shows only metadata (digests are irreversible), matching the
   EmailAddressesController precedent. State the choice in the README.
8. **The new controller is authenticated and HTML-only** (codex-review #1):
   `before_action :require_login` explicitly (MyController precedent, `my_controller.rb:20`
   — `login_required` defaults to 0 in `settings.yml:29`, so anonymous can otherwise
   reach it), **no** `accept_api_auth`, and non-HTML formats rejected — sudo mode
   deliberately passes API-format requests through (`sudo_mode.rb:154-160`), so a
   crafted `.json` POST would bypass both CSRF and sudo. Mandatory tests: anonymous
   GET/POST/DELETE redirect to login; `.json` create is refused.
9. **No silent eviction for PATs** (codex-review #2): `delete_previous_tokens`
   (`token.rb:134-147`) must not apply its max-instances cleanup to the `pat` action —
   automatic LRU revocation is right for sessions, wrong for named user-managed
   credentials (creating token 11 would silently kill an integration). Decision: no
   arbitrary cap for this slice; unbounded-per-user documented in the README, with a
   visible validation-error limit named as the follow-up if maintainers want one.
10. **Three-method Token lookup contract** (codex-review #3): `find_token` stays a pure
    lookup + constant-time verification (it serves recovery/registration/2FA flows that
    deliberately inspect expired tokens, `account_controller.rb:56-70`); a new
    `find_active_token` rejects expired tokens and inactive owners **then** performs the
    throttled `updated_on` write (so a locked user's attempt never records usage);
    `find_active_user` becomes a thin wrapper returning `find_active_token(...)&.user`.
    This also delivers the token-returning seam F5/F6 need with no inconsistency.
11. **Full PAT validation spec** (codex-review #4): name presence + max length 255;
    `expires_on` present **and** in the future on create (presence alone allows creating
    an already-expired token); boundary semantics fixed and tested — the token is valid
    through `expires_on` and rejected starting the following day; a test that the stored
    digest itself is not accepted as a bearer token; a test that `plain_value` is nil
    after reload.
12. **`Cache-Control: no-store` on every response containing `plain_value`**
    (codex-review #5) — without it the back/forward cache or an intermediary may retain
    the only copy of the secret. Header asserted in the functional tests.
13. **Migration reversibility defined** (codex-review #6): the value-limit widen keeps
    `default: ""` / `null: false`, and its `down` deletes `pat` rows before narrowing
    back to 40 (documented as destructive) — never a silent truncation.

---

## F1 — PAT data model (required, ~45 min)

Extend the existing `Token` registry in place — no new model. Register a `pat` action
via a new `:hashed` option on `add_action`; store SHA-256 hex digests in `tokens.value`
(plaintext from the existing `generate_token_value`, exposed once via
`attr_reader :plain_value`); mandatory future-dated `expires_on`; expired PATs purged by
`Token.destroy_expired`. Lookup follows the three-method contract (binding decision 10):
`find_token` pure, `find_active_token` enforces expiry + active owner and performs the
throttled `updated_on` last-used write (#43938 semantics: skip unless >1 min stale),
`find_active_user` wraps it. `delete_previous_tokens` skips the `pat` action — no silent
eviction (binding decision 9).

**Modules:** `app/models` (Token, User), `db/migrate`, `test/unit`.

| Change | File | Anchor |
|---|---|---|
| modify | `app/models/token.rb` | `add_action` :32, `generate_new_token` :47, `expired?` :52, `destroy_expired` :75, `find_token` :113, validations :22 |
| modify | `app/models/user.rb` | `has_one :api_token` :102 (add `has_many :pat_tokens`), `find_by_api_key` :553 (`Token.find_active_user('api', key) \|\| Token.find_active_user('pat', key)`, legacy first) |
| create | `db/migrate/20260818000001_change_tokens_value_limit.rb` | widen `tokens.value` 40→64 (SHA-256 hex; original limit at `001_setup.rb:194`) |
| create | `db/migrate/20260818000002_add_tokens_name_and_expires_on.rb` | nullable `name` (string) + `expires_on` (date) |
| tests | `test/unit/token_test.rb`, `test/unit/user_test.rb` | extend after :136-139 / :884-905 |

Key constraints: digesting is **pat-action-scoped** (generic digesting breaks every
legacy-key test); PAT value stays pure hex (the `/\A[a-z0-9]+\z/i` guard at
`token.rb:116` rejects prefixed formats); expiry enforcement and the last-used write
live in `find_active_token`, never in `find_token`, so recovery/registration flows that
inspect expired tokens (`account_controller.rb:56-70`) and locked-user attempts are
untouched; validations per binding decision 11 (name presence/length, future
`expires_on`, boundary = valid through the date); uniqueness of the stored digest,
digest-not-a-bearer, and `plain_value`-gone-after-reload each get an explicit test;
the widen migration's `down` follows binding decision 13.

## F2 — Auth-path integration & verification (required, ~30 min)

With F1's `find_by_api_key` seam, **both** controller auth paths light up with zero
logic changes: the header/key-param branch (`application_controller.rb:133`) and
Basic-with-key-as-username (`:152`) already delegate to `User.find_by_api_key`. 2FA
refusal (#35001, lines 147-150), the 401 `WWW-Authenticate` path (:293), sudo-mode
(`api_request?` short-circuit, `sudo_mode.rb:158`) and switch-user (:160-168) are
provably untouched. F2 is comments + proof.

**Modules:** `app/controllers` (comment-only), `test/unit`, `test/integration/api_test`.

| Change | File | Anchor |
|---|---|---|
| modify | `app/controllers/application_controller.rb` | comments at :132 and :143 only |
| tests | `test/unit/user_test.rb` | PAT resolves / expired nil / locked-user nil / legacy regression |
| tests | `test/integration/api_test/authentication_test.rb` | PAT via header, key param, Basic username (mirror :58/:72/:86); expired & revoked → 401; 2FA user + PAT ok while 2FA + password stays 401 (beside :49); optional switch-user mirror of :131 |
| tests | `test/integration/api_test/disabled_rest_api_test.rb` | PAT refused when `rest_api_enabled` off |

## F3 — Management UI in My account (required, ~50 min)

New `ApiTokensController` (index/create/destroy, `before_action :require_login`,
`require_sudo_mode :create, :destroy`, `self.main_menu = false`, HTML-only — no
`accept_api_auth`, non-HTML formats rejected; binding decision 8), scoped to
`User.current`. Create re-renders index with the one-time plaintext in a highlighted box
(no redirect — plaintext lives only in that response) and sets
`Cache-Control: no-store` via `no_store` on that response (binding decision 12). Sidebar link inside the existing `Setting.rest_api_enabled?` block. An
"expired" badge for past-`expires_on` tokens not yet purged (they vanish when
`destroy_expired` runs — document this lifecycle in the README).

**Modules:** `app/controllers` (new), `app/views/api_tokens` (new) + `app/views/my`,
`config` (routes, en.yml), `test/functional`, `test/integration`.

| Change | File | Anchor |
|---|---|---|
| create | `app/controllers/api_tokens_controller.rb` | precedent: `email_addresses_controller.rb` |
| create | `app/views/api_tokens/index.html.erb` | plaintext box mirrors `my/show_api_key`; list table + inline create form mirrors `email_addresses/_index` |
| modify | `config/routes.rb` | after :98 — `get/post 'my/api_tokens'`, `delete 'my/api_tokens/:id'` |
| modify | `app/views/my/_sidebar.html.erb` | inside `rest_api_enabled?` block (:21-48) |
| modify | `config/locales/en.yml` | `notice_` :181, `field_expires_on` :297, `label_api_token*` + `label_token_*` :1032, `button_revoke` :1189, `text_api_token_shown_once` |
| create | `test/functional/api_tokens_controller_test.rb` | plaintext-once, digest-not-plaintext stored, cross-user 404, validation errors, anonymous GET/POST/DELETE → login redirect, `.json` create refused, `Cache-Control: no-store` header on the plaintext response |
| tests | `test/functional/my_controller_test.rb` :827+, `test/integration/routing/my_test.rb` :34-35, `test/integration/sudo_mode_test.rb` :188+ | sidebar link; routing (critic-flagged, owned by F3); sudo challenge-then-replay preserves token params |

## F4 — Global PAT-creation toggle (optional #1, ~35 min)

*Honest labeling per codex-review: this is a global on/off switch, not the per-user/role
gating Dennis Buehring asked for. It's still the right first slice (master switch), but
the README must state that genuine per-user/group policy is deferred — a role-level
flag with "any role grants" semantics can be layered on top later without rework.*

New boolean admin Setting `rest_api_pat_creation_enabled` (default 1,
`security_notifications: 1`) on the API settings tab, surfaced as
`User#pat_creation_allowed?` (precedent `own_account_deletable?`, `user.rb:814`).
A Role permission was evaluated and **rejected**: `AccessControl` permissions are
membership-scoped (`User#roles` is membership-derived, `user.rb:624`), so API-only users
without projects could never be granted it. No migration; `Setting.load_available_settings`
auto-defines the accessor. Enforcement (before_action 403 + hidden form) lands in F3's
controller/view. Gates creation only — existing PATs keep authenticating.

**Files:** modify `config/settings.yml` (:333-335), `app/views/settings/_api.html.erb`
(:4), `config/locales/en.yml` (:492), `app/models/user.rb` (:814); tests in
`test/unit/user_test.rb` (`with_settings`) and `test/functional/settings_controller_test.rb`.

## F5 — Scoped tokens (optional #2, ~60 min)

Nullable `tokens.scopes` text column (space-separated, Doorkeeper storage convention —
named `scopes`, not `scope`, to avoid the AR DSL). Valid names =
`Redmine::AccessControl.permissions.map(&:name) + [:admin]` — the exact list Doorkeeper
registers at `30-redmine.rb:51-52`. On auth, the model lookup sets
`user.oauth_scope = token.scope_list | AccessControl.public_permissions.map(&:name)`
(the public-permission union is load-bearing: `Role#allowed_permissions` at
`role.rb:308-309` intersects against *all* permissions, so omitting it silently loses
anonymous-level access — pinned by a dedicated test). Blank scopes ⇒ `oauth_scope` nil ⇒
full access (backward compatible; defend in README). Zero changes to
`admin?`/`allowed_to?` — existing plumbing enforces.

**Files:** create `db/migrate/20260818000005_add_scopes_to_tokens.rb`,
`app/views/api_tokens/_scopes.html.erb` (mirrors `doorkeeper/applications/_form` :15-38);
modify `app/models/token.rb` (scope_list/validation), `app/models/user.rb` (assignment in
the F1 seam), `app/controllers/api_tokens_controller.rb` (permit `scopes[]`),
`config/locales/en.yml` (reuse OAuth keys :1172/:1365/:1369 + token-generic additions);
tests across token/user unit, authentication integration (in-scope 200 / out-of-scope
403 / public-endpoint 200 / non-admin scope denies switch-user), and the F3 functional file.

## F6 — Authentication event logging (optional #3, ~60 min)

*Renamed per codex-review: this instruments authentication decisions only — it cannot
carry the final response status and is not the queryable per-request audit log the
upstream pillar describes (token, endpoint, method, IP, timestamp, response status,
query/export, anomaly handling). Useful groundwork, but the README and commit message
must call it "authentication event logging", not the audit-logging pillar.*

One event, `api_authentication.redmine` (precedent: `receive.action_mailer`,
`mail_handler.rb:50`), emitted at each decision point in `find_current_user` — api-key/PAT,
OAuth (before `doorkeeper_render_error`), Basic incl. the 2FA refusal and
must-change-password early returns. Payload: auth method, success/failure_reason
(`:invalid/:expired/:twofa_required`), user, token type/id (via F1's token-returning
lookup — no second query), HTTP method/path/IP — **never the presented key or digest**
(enforced by a negative test; plugins can subscribe to the same event). Subscriber
`Redmine::ApiAuditLogger` writes one structured line, gated by an opt-in
`api_audit_logging` flag in `configuration.yml`. DB-backed queryable log + admin UI:
deferred, README. Pre-auth 403s from F7 are intentionally un-audited (never reach auth).

**Files:** create `lib/redmine/api_audit_logger.rb`, `config/initializers/api_auth_events.rb`
(subscribe in initializer body, not `to_prepare` — avoids dev-reload double-subscription),
`test/unit/lib/redmine/api_audit_logger_test.rb`; modify
`app/controllers/application_controller.rb` (:112-158 + helper near :728),
`app/models/token.rb` (`find_active_token` / `expired_key?` after :113-126),
`config/configuration.yml.example` (~:171).

## F7 — Granular endpoint control (optional #4, ~50 min)

Serialized list Setting `disabled_api_endpoints` (default `[]`, keyed by
`controller_name` — the natural key since `accept_api_auth` registers per controller).

**Enforcement redesigned per codex-review:** gating `accept_api_auth?` alone only
disables *authentication* — on installs with `login_required=0`, public endpoints would
keep serving anonymous `.xml/.json`. True endpoint control needs an early guard: a
`before_action :check_api_endpoint_enabled` placed ahead of authorization in
`ApplicationController` that renders 403 for any `api_request?` (:723) whose
`controller_name` is on the disabled list — regardless of whether the action is public.
(Keep the `accept_api_auth?` conjunct too, so disabled endpoints also drop out of the
auth negotiation.) Choices enumerated from `ApplicationController.descendants` with an
`eager_load!` guard for dev mode. Known naming divergences to label-map:
`/time_entries` → `timelog`, `/memberships` → `members`. Tests must cover the
anonymous-public-endpoint case explicitly.

**Files:** modify `app/controllers/application_controller.rb` (:654),
`config/settings.yml` (:336-338), `app/helpers/settings_helper.rb` (near :76),
`app/views/settings/_api.html.erb` (:4), `config/locales/en.yml` (:492),
`test/functional/settings_controller_test.rb`, `test/helpers/settings_helper_test.rb`;
create `test/integration/api_test/disabled_api_endpoints_test.rb` (mirrors
`disabled_rest_api_test.rb`).

## F8 — CORS (OMITTED per codex-review)

*Cut from the plan: the review judged the contract incomplete for the time budget
(API-path scoping, `Vary` merging, exact-origin matching semantics on top of the
preflight handling) and recommended omission. The design below is retained for reference
only, as the starting point if CORS is ever picked up; it does not count toward any
slice.*

Custom ~70-line Rack middleware `Redmine::Cors::Middleware` (no new gem — defended
against rack-cors in the README), inserted at position 0 from
`config/initializers/cors.rb`. Origins from a flat `cors_allowed_origins` key in
`configuration.yml` (infra config, no DB in the middleware hot path — the same objection
class Holger Just raised in #43938; restart-required, no admin UI: stated limits).
No-op when unconfigured; echoes `Access-Control-Allow-Origin` + `Vary: Origin`;
short-circuits preflight OPTIONS with 204 (routes define no OPTIONS, so they'd 404);
**never** emits `Allow-Credentials` — session cookies stay unusable cross-origin, browser
clients authenticate with a PAT via `X-Redmine-API-Key`. Constant is `Redmine::Cors`
(zeitwerk: no CORS inflection registered).

**Files:** create `lib/redmine/cors.rb`, `config/initializers/cors.rb`,
`test/integration/api_test/cors_test.rb` (modeled on `jsonp_test.rb`),
`test/unit/lib/redmine/cors_test.rb`; modify `config/configuration.yml.example` (~:226).

## F9 — Test & fixture gates (continuous)

- **No `tokens.yml` changes** (binding decision above). No existing test asserts absolute
  `Token.count` (verified — all use `assert_difference` or `delete_all` first).
- `db/schema.rb` is gitignored/absent ⇒ after each new migration:
  `RAILS_ENV=test bundle exec rake db:migrate`.
- Baseline before coding, then gate each feature on: `test/unit/token_test.rb`,
  `test/unit/user_test.rb`, `test/functional/my_controller_test.rb` (whole file),
  `test/integration/api_test/authentication_test.rb`, `disabled_rest_api_test.rb`,
  `rake test:routing`; finish with full `bundle exec rake test` + `rubocop` on touched files.
- **At-risk files that gate regressions far from the auth code** (do not edit; watch):
  `test/functional/issues_custom_fields_visibility_test.rb` (:80/:125 legacy key-param
  auth), `test/integration/api_test/users_test.rb` (:277-286 api_key exposure),
  `test/system/api_key_copy_test.rb` (my/account markup; outside `rake test`, needs Chrome).
- `test_helper.rb:40` globally disables sudo ⇒ sudo coverage only via the
  `stubs(:enabled?)` pattern in `sudo_mode_test.rb`.
- The `delete_previous_tokens` eviction no longer applies to PATs (binding decision 9);
  pin that with a test — creating an 11th PAT must NOT delete the oldest one. (The
  original interplay — the throttled `updated_on` write mutating the eviction sort key
  at `token.rb:139` — is thereby defused rather than merely tested.)

## F10 — README (new work item, finalized last)

Owner of every "defend in README" item the features accumulated: hashed-storage break
from Token plaintext semantics; expired-token purge lifecycle; sudo-mode scoping choice;
F4 default-on semantics (no admin bypass); F5 unscoped-means-full-access and the
`authorized_by_oauth?` side effect (hides api_key in `users/show.api.rsb:14`, makes
switch-user require the admin scope); F6 deferred DB audit table; F7
anonymous-access limit; admin visibility deferral; rate-limiting (#43881-claimed)
and key rotation (#44063) non-goals; en.yml-only locales; run/verify instructions.
Additions from codex-review: state plainly that **legacy API keys remain plaintext,
non-expiring, and fully privileged** — PATs are an additive improvement until legacy
keys can be disabled; **discourage the `key=` query parameter** (credentials leak into
URLs, browser history, and access logs — prefer the `X-Redmine-API-Key` header); note
the no-cap-per-user decision and the F4 relabeling (global toggle, per-user policy
deferred); F6 is authentication event logging, not the full audit pillar.

---

## Consolidated file-change matrix

| File | F1 | F2 | F3 | F4 | F5 | F6 | F7 | F8 |
|---|---|---|---|---|---|---|---|---|
| `app/models/token.rb` | ✏️ | | | | ✏️ | ✏️ | | |
| `app/models/user.rb` | ✏️ | | | ✏️ | ✏️ | | | |
| `app/controllers/application_controller.rb` | | 💬 | | | | ✏️ | ✏️ | |
| `app/controllers/api_tokens_controller.rb` | | | ➕ | 🔒 | ✏️ | | | |
| `app/views/api_tokens/*` | | | ➕ | | ➕ | | | |
| `app/views/my/_sidebar.html.erb` | | | ✏️ | | | | | |
| `app/views/settings/_api.html.erb` | | | | ✏️ | | | ✏️ | |
| `app/helpers/settings_helper.rb` | | | | | | | ✏️ | |
| `config/routes.rb` | | | ✏️ | | | | | |
| `config/settings.yml` | | | | ✏️ | | | ✏️ | |
| `config/locales/en.yml` | | | ✏️ | ✏️ | ✏️ | | ✏️ | |
| `config/configuration.yml.example` | | | | | | ✏️ | | ✏️ |
| `config/initializers/*` (new) | | | | | | ➕ | | ➕ |
| `lib/redmine/*` (new) | | | | | | ➕ | | ➕ |
| `db/migrate/*` (new) | ➕➕ | | | | ➕ | | | |
| `test/unit/token_test.rb` | ✏️ | | | | ✏️ | ✏️ | | |
| `test/unit/user_test.rb` | ✏️ | ✏️ | | ✏️ | ✏️ | | | |
| `test/unit/lib/redmine/*` (new) | | | | | | ➕ | | ➕ |
| `test/functional/api_tokens_controller_test.rb` | | | ➕ | ✏️ | ✏️ | | | |
| `test/functional/my_controller_test.rb` | | | ✏️ | | | | | |
| `test/functional/settings_controller_test.rb` | | | | ✏️ | | | ✏️ | |
| `test/helpers/settings_helper_test.rb` | | | | | | | ✏️ | |
| `test/integration/api_test/authentication_test.rb` | | ✏️ | | | ✏️ | ✏️ | | |
| `test/integration/api_test/disabled_rest_api_test.rb` | | ✏️ | | | | | | |
| `test/integration/api_test/*` (new) | | | | | | | ➕ | ➕ |
| `test/integration/routing/my_test.rb` | | | ✏️ | | | | | |
| `test/integration/sudo_mode_test.rb` | | | ✏️ | | | | | |

✏️ modify ➕ create 💬 comment-only 🔒 enforcement point for another feature's gate

**Committed scope for the ~2h guideline: F0 + F1 + F2 + F3 + F10** (the nine feature
plans total far more than 2h — optionals are cut ruthlessly, exactly as the challenge
instructs; F5 is the first add-on if time remains, and only once the entire required
slice is green — per codex-review's execution order. F8 is omitted outright.)

Environment note: codex-review could not run the baseline (shell Ruby 4.0.6 vs the
Gemfile's `< 3.5` requirement). Already resolved here: Homebrew `ruby@3.4` + Docker
Postgres are set up and the full baseline suite is green (5479 runs, 0 failures,
0 errors, 35 expected skips) — see CLAUDE.md for the env vars parallel runs need.
