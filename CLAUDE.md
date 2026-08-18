# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Redmine — a project management web application built on Ruby on Rails 7.2 (Ruby 3.2–3.4), licensed GPLv2. This checkout is currently a detached HEAD at the `6.1.2` tag (6.1-stable line). Upstream development happens on https://www.redmine.org (Subversion, mirrored to GitHub); GitHub PRs are not reviewed by core developers.

Frontend uses importmap-rails + Stimulus + Propshaft — there is no JS build step. The only Node dependency is stylelint.

## Setup

```
cp config/database.yml.example config/database.yml   # then edit; both development and test DBs are needed
bundle install
bundle exec rake generate_secret_token
bundle exec rake db:migrate
bundle exec rake redmine:load_default_data           # optional: default roles/trackers/statuses/workflow
bin/rails server
```

## Tests

Tests are Minitest, in `test/unit`, `test/functional`, `test/integration` (incl. `test/integration/api_test`), and `test/system` (Capybara/Chrome).

```
bundle exec rake test                       # full suite (excludes system tests)
ruby test/unit/issue_test.rb                # single file
ruby test/unit/issue_test.rb -n test_create # single test
PARALLEL_WORKERS=8 bundle exec rake test    # parallel
bin/rails test:system                       # Capybara tests (needs Chrome in PATH)
bundle exec rake test:routing               # routing tests only
```

- Local setup here: Postgres 14 runs in Docker on port 47948 (`docker compose up -d`; compose file is gitignored), and tests run with Homebrew `ruby@3.4` (`export PATH="/opt/homebrew/opt/ruby@3.4/bin:$PATH"`).
- On macOS, `PARALLEL_WORKERS` forking segfaults the `pg` gem in `connect_start` unless you set `PGGSSENCMODE=disable OBJC_DISABLE_INITIALIZE_FORK_SAFETY=YES` first.
- All fixtures are loaded globally (`fixtures :all` in `test/test_helper.rb`); tests are transactional. Fixtures live in `test/fixtures/` and are shared across the whole suite — changing one can break unrelated tests.
- SCM tests need test repositories: `rake test:scm:setup:all` (unpacked into `tmp/test/`); they are skipped if repositories are absent. LDAP tests are likewise skipped without a server at 127.0.0.1:389 (override with `REDMINE_TEST_LDAP_SERVER`).
- Test helpers: `test/object_helpers.rb` provides generators like `Issue.generate!`, `User.generate!`.

## Lint

```
bundle exec rubocop [file ...]                          # uses .rubocop.yml + .rubocop_todo.yml
npx stylelint "app/assets/stylesheets/**/*.css"         # after `yarn install`
```

## Architecture

Classic Rails monolith (fat models, no service layer). The non-obvious, cross-cutting pieces:

- **Central registry** — `lib/redmine/preparation.rb` (run from `config/initializers/30-redmine.rb`) declares all permissions (`AccessControl.map`), menus (`MenuManager.map`), activity providers, and search providers. Adding any new permission/menu item/searchable type starts here.
- **Authorization** — role-based per project. Permissions declared in `preparation.rb` map to controller/actions; controllers enforce via `before_action :authorize` and code checks `User#allowed_to?(permission, project)`. Project features are gated by `EnabledModule` (the `:project_module` option in permission declarations).
- **Mass assignment** — models use `Redmine::SafeAttributes` (`safe_attributes` declarations, `Issue#safe_attributes=`) rather than strong parameters; whether an attribute is writable can depend on the current user's permissions and workflow rules.
- **Query system** — `app/models/query.rb` is the base for `IssueQuery`, `ProjectQuery`, `TimeEntryQuery`, `UserQuery`, etc. It powers all filterable/sortable list views, saved queries, and CSV/API output. New list filters/columns are added in the Query subclass, not the controller.
- **Custom fields** — `CustomField` (per-type subclasses like `IssueCustomField`) + `CustomValue`, with rendering/validation delegated to format classes in `lib/redmine/field_format.rb`.
- **Issue lifecycle** — changes are recorded as `Journal`/`JournalDetail`; status transitions are constrained by `WorkflowTransition`/`WorkflowPermission` per (tracker, role, old status, new status). Issues and projects are nested sets (`lib/redmine/nested_set/`).
- **Model mixins** — `lib/plugins/acts_as_*` (attachable, watchable, searchable, event, activity_provider, customizable, tree) give models their cross-cutting behaviors; `lib/redmine/acts/` adds positioned/mentionable. When adding a feature like attachments or watchers to a model, use these.
- **Plugin & hook system** — third-party plugins go in `plugins/` and register via `Redmine::Plugin.register`; core exposes extension points through `lib/redmine/hook.rb` (`call_hook` in views/controllers). Keep `call_hook` sites intact when editing views.
- **REST API** — controllers opt in with `accept_api_auth`; responses are rendered by `*.api.rsb` builder templates (custom Builder DSL in `lib/redmine/views/builders/`) serving both XML and JSON from one template. API tests live in `test/integration/api_test/`.
- **Settings** — application settings are `Setting` records with defaults in `config/settings.yml` (accessed as `Setting.foo`); infrastructure config (mail, SCM binaries, attachments) is `config/configuration.yml`. `Setting.clear_cache` matters in tests.
- **SCM integration** — repository adapters in `lib/redmine/scm/adapters/` behind `Repository` model subclasses (`app/models/repository/`).
- **i18n** — all user-facing strings go through `l(:label_...)` with translations in `config/locales/` (`en.yml` is the base).

Source files carry the GPL header block — keep it when creating new Ruby files alongside existing ones.
