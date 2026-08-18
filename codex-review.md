The plan is directionally strong, but I would not implement it unchanged. There are several correctness and security gaps in the required slice, plus some optional features that do not actually satisfy their stated pillar.

The official ticket still defines PATs as multiple named tokens with mandatory expiration, hashed storage, last-used tracking, self-service management, and legacy-key compatibility. [Redmine #43881](https://www.redmine.org/issues/43881)

## Required corrections

1. **The new controller must require authentication.**

   [PAT_PLAN.md](/Users/ikardanov/Desktop/taxd/redmine/PAT_PLAN.md:94) specifies sudo protection but omits:

   ```ruby
   before_action :require_login
   ```

   Redmine’s existing [MyController](/Users/ikardanov/Desktop/taxd/redmine/app/controllers/my_controller.rb:20) has this explicitly. Global login is disabled by default in [settings.yml](/Users/ikardanov/Desktop/taxd/redmine/config/settings.yml:29), and sudo mode deliberately does nothing for anonymous users or API-format requests in [sudo_mode.rb](/Users/ikardanov/Desktop/taxd/redmine/lib/redmine/sudo_mode.rb:154).

   Without `require_login`, anonymous requests can reach `index`, and crafted `.json` requests can bypass CSRF and sudo and execute `create` against the anonymous user. Add anonymous GET/POST/DELETE and non-HTML-format tests.

2. **`max_instances: 10` must not silently revoke a named integration.**

   The existing [Token callback](/Users/ikardanov/Desktop/taxd/redmine/app/models/token.rb:134) automatically deletes old rows before creating another token. For PATs, creating token 11 would silently revoke the least recently used integration.

   [F9 notices this interaction](/Users/ikardanov/Desktop/taxd/redmine/PAT_PLAN.md:223), but proposes only testing it. It should be redesigned:

    - Prefer no arbitrary maximum for this challenge; or
    - Enforce a visible limit and reject creation with a validation error.

   Automatic eviction is appropriate for sessions, not user-managed named credentials.

3. **The last-used update is placed in the wrong lookup layer.**

   [F1 says to update inside `Token.find_token`](/Users/ikardanov/Desktop/taxd/redmine/PAT_PLAN.md:51), calling that “verbatim” upstream behavior. The accepted 7.0 implementation updates in `find_active_user`, after confirming that the owner is active—not in `find_token`. [Redmine #43938](https://www.redmine.org/issues/43938)

   This matters because generic `find_token` is also used for recovery, registration, and 2FA tokens, including flows that deliberately inspect expired tokens in [AccountController](/Users/ikardanov/Desktop/taxd/redmine/app/controllers/account_controller.rb:56). It would also mark a locked user’s attempted authentication as successful usage.

   A cleaner contract is:

    - `find_token`: pure lookup and constant-time verification.
    - `find_active_token`: reject expired tokens and inactive owners, then throttle `updated_on`.
    - `find_active_user`: wrapper returning `find_active_token(...).user`.

   That also resolves the inconsistency between the token-returning seam promised at [lines 35–37](/Users/ikardanov/Desktop/taxd/redmine/PAT_PLAN.md:35) and the user-returning implementation described at [line 65](/Users/ikardanov/Desktop/taxd/redmine/PAT_PLAN.md:65).

4. **PAT validation is underspecified.**

   Presence of `expires_on` alone allows creation of an already-expired PAT. Multiple “named” tokens could also have blank names.

   Define and test:

    - PAT name presence and maximum length.
    - `expires_on` must be in the future.
    - Whether the token remains valid through the selected date or expires at its start.
    - Exact expiration-boundary behavior.
    - Stored digest cannot itself be used as a bearer token.
    - `plain_value` disappears after reload.

5. **The one-time-secret response needs `Cache-Control: no-store`.**

   [F3 renders the plaintext directly](/Users/ikardanov/Desktop/taxd/redmine/PAT_PLAN.md:96), but does not call `no_store`. Without it, browser back/forward cache or an intermediary may retain the only displayed copy. Call `no_store` on every response containing `plain_value` and test the header.

6. **Migration rollback behavior needs definition.**

   Narrowing `tokens.value` back from 64 to 40 characters will fail or truncate if PAT rows exist. The limit-changing migration should either delete PAT rows before rollback, explicitly be irreversible, or document a safe `down` strategy. Preserve the existing `default: ""` and `null: false` attributes when changing the column.

## Optional feature problems

- **F4 does not implement role- or user-gated creation.** A single global boolean enables or disables PATs for everyone. That does not answer the request for “specific users” described in [PAT_REQUIREMENTS.md](/Users/ikardanov/Desktop/taxd/redmine/PAT_REQUIREMENTS.md:164). Either design a genuine per-user/group policy or defer it honestly.

- **F6 is authentication instrumentation, not the audit-logging pillar.** It logs authentication decisions but cannot include the final response status and does not record every API call in a queryable format. The upstream proposal calls for token, endpoint, method, IP, timestamp, response status, querying/export, and anomaly handling. It is still useful, but should be named “authentication event logging,” not “structured API audit logging.”

- **F7 disables authentication, not endpoints.** Changing [accept_api_auth?](/Users/ikardanov/Desktop/taxd/redmine/app/controllers/application_controller.rb:654) means protected endpoints eventually return 403, but public API endpoints may continue anonymously. This contradicts the plan’s claim that F7 produces universal “pre-auth 403s.” True endpoint control needs an early API request guard that returns 403 regardless of whether the action is public.

- **F8’s CORS contract is incomplete.** A PAT request using `X-Redmine-API-Key` requires correct preflight `Allow-Methods` and `Allow-Headers`, not only `Allow-Origin`. The middleware should also be limited to API paths, merge existing `Vary` values correctly, and define exact origin matching. Given the time constraint, I would omit F8.

## What the plan gets right

The strongest decisions should be retained:

- Core implementation rather than a monkey-patching plugin.
- Reusing `Token` with a PAT-specific hashed-storage option.
- SHA-256 for a high-entropy random bearer token and one-time plaintext display.
- Preserving the legacy API key during transition.
- Central integration through `User.find_by_api_key`, which naturally covers header, query parameter, and Basic authentication.
- Runtime-generated test tokens instead of global fixtures.
- Reusing `updated_on` with a one-minute throttle.
- Broad unit, functional, integration, routing, sudo, and regression coverage.
- Explicitly excluding rate limiting.

The README should additionally state that legacy keys remain plaintext, indefinite, and fully privileged, so PATs are only an additive security improvement until legacy keys can be disabled. It should also discourage `key=` query parameters because they leak credentials into URLs and access logs.

## Recommended execution order

1. Establish a supported Ruby 3.2–3.4 environment and run the baseline.
2. Create the work branch from detached tag `6.1.2`.
3. Implement the model, migrations, validation, lookup, expiry, and last-used semantics.
4. Integrate authentication and complete API regression tests.
5. Add the authenticated, sudo-protected, no-store management UI.
6. Complete full tests, RuboCop, README, commit history, and raw AI-session-log deliverables.
7. Attempt scopes only if the entire required slice is green.

The current shell is using Ruby 4.0.6, while [Gemfile](/Users/ikardanov/Desktop/taxd/redmine/Gemfile:3) requires Ruby `< 3.5`, so Bundler currently refuses to start. I therefore could not execute the baseline test suite. The checkout is correctly at tag `6.1.2`, but it is a detached HEAD, as the plan notes. No repository files were changed.