This is a web application built with Phoenix, Ash Framework, and PostgreSQL.

## Technology Stack

| Layer | Library |
|-------|---------|
| Data | Ash |
| Database | Ecto + AshPostgres + PostgreSQL |
| Web | AshPhoenix |
| Caching | Nebulex |
| Background jobs | AshOban |
| HTTP client | Req |
| JSON | Jason |
| Observability | OpenTelemetry |
| Metrics | Telemetry |
| Testing | ExUnit |
| Test coverage | Excoveralls |
| AI tooling | Tidewave (MCP dev server), AshAI |
| Linting | Credo, Styler |
| Static analysis | Dialyxir |
| Dep usage checks | usage_rules |

### Prohibited Libraries

- HTTPoison, Tesla, Mint — use Req
- Poison — use Jason
- Cachex — use Nebulex

## Coding Style

Follow the [Elixir Style Guide](https://github.com/christopheradams/elixir_style_guide) and [OTP design principles](https://www.erlang.org/doc/system/design_principles.html).

- Use `with` for handling multiple operations that may fail
- Use pipe operator (`|>`) for chaining
- Prefer simple functions with pattern matching over complex ones
- Limit line length to 80 characters
- Prefer `case` statements for multi-branch conditionals
- Always create typespecs for public functions but avoid `any()` and `term()` types when possible
- Use descriptive function names with `?` suffix for boolean functions
- Use `@doc` and `@moduledoc` for inline documentation
- Put all `.md` files except `README` and `AGENTS` in `docs/` folder

## Feature Implementation Flow

1. Plan the feature and ask for feedback
2. Create a new branch from `develop` for the feature
3. Implement tests first (TDD) and ask for approval
4. Implement the feature code
5. Make sure code is compilable by `mix compile` and has no warnings
6. Run all tests with `mix test` and ensure they pass
7. Make sure code runs in `iex -S mix phx.server` without errors
8. Check with `mix dialyzer` for type issues
9. Update documentation and AGENTS.md if needed
10. Run `mix format` to ensure code style compliance
11. Create a pull request **against `develop`** and ask for review
    (`main` only accepts the automatic `develop` → `main` release PR —
    see `docs/contributing.md`)
12. Address any feedback from the review

## Project Guidelines

- Use `mix precommit` alias when you are done with all changes and fix any pending issues
- `Camelot.Accounts.User` has **two** auth strategies: `magic_link` and `github` ("Log in with GitHub"). GitHub sign-in reuses the GitHub App's OAuth credentials (`GITHUB_APP_CLIENT_ID` / `GITHUB_APP_CLIENT_SECRET`), identifies returning accounts by `github_user_id` (not email), and installs the App as part of the login round-trip — see `docs/self-hosting/github-app.md`. Magic link can be switched off at runtime with `MAGIC_LINK_ENABLED=false` (`Camelot.Accounts.MagicLink.enabled?/0`); the strategy stays declared, and `CamelotWeb.Plugs.MagicLinkGate`, `SendMagicLink` and a `data-magic-link` root attribute + CSS enforce it
- Both authenticated live sessions mount `CamelotWeb.OnboardingHook`, which renders the first-login setup guide (welcome modal + checklist strip) from `CamelotWeb.Layouts.app`. Steps are *detected* by `CamelotWeb.Onboarding.status/1`, never hard-coded; users carrying `onboarding_completed_at` short-circuit the hook before it queries anything. A LiveView that completes a step can tick it live with `send(self(), {:onboarding, :refresh})`. The agent key step (id `claude_token`, done by any `CamelotWeb.Onboarding.agent_key_kinds/0` credential) is completed inside the guide by `CamelotWeb.Onboarding.AgentKeyForm`, submitted to the hook as `onboarding_credential_save`
- The board enforces the two prerequisites a task actually needs, independently of the guide. A user with no project is sent from `/` to `/projects` with a flash rather than shown a New Task form that cannot be submitted, and the form's **CLI Agent** select renders every agent but `disabled` and labelled "— API key absent" when the current user holds none of its `required_credential_kinds` (`Camelot.Accounts.UserCredentials`); `create_task` refuses the same pick server-side. Both refusals capture `task_form_blocked` with a `reason`, once per mount
- The board's sort, filters (project, agent, effective model, title search) and Done page size live in the URL (`CamelotWeb.BoardView`, which only parses params). Every filter, the sort, the Done `LIMIT` and its count run in Postgres through the `Camelot.Board.Task` `:board` read action (`Camelot.Board.board_tasks/2`, sorted by `Task.Preparations.BoardSort`); `BoardLive` only groups the already-ordered active cards by the `board_column` calculation, the SQL twin of `Camelot.Board.Column.stage_for/2`. Do not sort or filter cards in Elixir
- Use the already included `:req` (`Req`) library for HTTP requests
- `Camelot.Cache` is the application-wide Nebulex cache (node-local ETS, supervised from `Camelot.Application`) — namespace your own keys and always pass a per-entry `ttl:`, treat a cache error as a miss, and never cache anything a miss can't recompute. The task form's **Model** dropdown is the first caller: `Camelot.Agents.ModelDiscovery` asks the provider which models a *user's own* credential may use (`Agent.models_probe`) and memoises it for an hour, falling back to the admin-pinned `Agent.available_models` whenever discovery can't answer
- `POSTHOG_API_KEY` / `POSTHOG_API_HOST` drive both server-side capture (`Camelot.Telemetry.PostHogHandler`) and browser-side capture (`CamelotWeb.PostHogConfig`, `posthog-js` in `assets/js/app.js`) — both are disabled unless the key is set. Browser exception and console-log capture is configured in code (`assets/js/posthog_options.mjs`, tested with `cd assets && npm test`), not left to PostHog project toggles. Release builds upload JS sourcemaps to PostHog when the `POSTHOG_CLI_API_KEY` / `POSTHOG_CLI_PROJECT_ID` repo secrets (and optional `POSTHOG_CLI_HOST` variable) are set — see `docs/telemetry.md`
- Product events go through `Camelot.Telemetry.Capture` — never `PostHog.capture` directly. Which Ash actions are events lives in `Camelot.Telemetry.Events`; failure branches classify their cause with `Camelot.Telemetry.Reason` (or `Camelot.Telemetry.TaskFailure` for a failed run) so every `reason` property is a bounded enum, never an `inspect/1` string. The full event catalogue is `docs/telemetry.md`
- A process that works for a user calls `Camelot.Telemetry.Context.put_person_metadata/1`, which sets `user_id` for the logs and `distinct_id` for PostHog together — without it a backend crash reaches error tracking as `"unknown"`. `CamelotWeb.Plugs.RequestContext` clears both per request. Oban job failures reach the same place through `Camelot.Telemetry.JobFailures`; Oban itself logs nothing
- `DEPLOYMENT_ENV` names the deployment — set it to `production` on the prod app only. It becomes the `environment` property on every PostHog capture, server-side and in the browser, and drives `is_internal`. Unset defaults to `test`, the same variable and same default as the otel collector gateway; `config_env()` is deliberately *not* the fallback, since the test cluster runs the same `MIX_ENV=prod` release and would otherwise be indistinguishable from production in the shared PostHog project
- `AHREFS_ANALYTICS_KEY` renders the Ahrefs Web Analytics snippet in the app and docs layouts (`CamelotWeb.AhrefsConfig`) — set it on the production app only, since the test cluster runs the same `MIX_ENV=prod` release
- Issues labelled `camelot` become tasks, and the plan review, approval and merge summary round-trip through the issue; who may drive that from GitHub is decided by `Camelot.Github.IssueTrust` (project membership via `User.github_user_id`, never `author_association`; an owner's 👍 on an issue vouches for the labels added before it, so bot-opened issues can be approved) — see `docs/guides/github-issues-workflow.md` for the labels, commands and trust rules
- Tasks can link to each other (`:blocks`, `:parent_of`, `:relates_to`), including across projects — see `docs/task-links.md` for gating, stacked branches and the rebase-notice flow
- Dispatch is usage-aware: `Camelot.Scheduling.Gate` (pure) holds a queued card back for its creator's weekly cap / run windows (`Camelot.Agents.UsagePolicy`, per user + agent, overridable per card) or a future `start_at`, and promotes cards whose `deadline_at` is near. Usage readings are `Camelot.Agents.UsageSnapshot`s keyed by **credential** (env-var keys fall back to user + kind), parsed from Claude's `rate_limit_event` after every run or typed in by hand. Everything is stored in UTC — `User.time_zone` is UI-only, via `Camelot.TimeZone`. See `docs/guides/usage-scheduling.md`
- Recurring tasks: a `Camelot.Board.RecurrenceRule` (set from the task page's Schedule → Repeat) owns a series of ordinary cards with at most **one open card** at a time. When that card reaches `:done`/`:cancelled`, the every-minute `:spawn_next` trigger creates the next one for the first occurrence after now (one card, never a backlog), copied from the latest card and pinned with `start_at`. Occurrences are local wall-clock times in the zone stored on the rule — the one exception to "UTC everywhere", computed by the pure `Camelot.Scheduling.Recurrence`. The primary `Task` `:update` only works until a card starts (`Task.Validations.NotStarted`). See `docs/guides/recurring-tasks.md`
- Five built-in Agent CLIs are seeded: `claude_code`, `codex`, `kimi` (Kimi Code), `antigravity` (Google Antigravity CLI, `agy`) and `opencode` (OpenCode CLI). Each has a `Camelot.Agents.*Defaults` module as the single source of truth for its seed row, data migration and tests. Kimi takes **one** `:kimi_api_key` credential for both key sources (Code Console or Open Platform): the runner entrypoint (`kimi_configure` in `runner-images/base/entrypoint.sh`) and `ModelDiscovery`'s `"candidates"` probe both try the endpoints in order and use the first that accepts the key, and model values are `kimi-code/<id>` aliases — see `docs/agents/kimi-code.md`. Antigravity takes one `:gemini_api_key`, exported to the runner as both `GEMINI_API_KEY` and `GOOGLE_API_KEY`, and passes `--settings '{"modelProvider":"gemini"}'` so `agy` reads `GEMINI_API_KEY` rather than blocking on OAuth sign-in; its `models_probe` is seeded empty (Google's `/v1beta/models` ids are not the ids `agy --model` takes), so the pinned list is offered; `ModelDiscovery` still supports the `"google"` auth strategy (`x-goog-api-key`) and `"strip_prefix"` for admins who opt in — see `docs/agents/antigravity.md`. OpenCode is the only keyless agent: `required_credential_kinds` is `[]` and it runs pinned free `opencode/*` models (default `opencode/deepseek-v4.1-flash-free`) with no `models_probe`. Its `:opencode_jsonl` parser sums `step_finish` cost and tokens, and `UsageLimit` never pauses an `opencode` run (no credential row to mark), so a free-tier 429 takes the normal retry path. Runs load only the managed `runner-images/opencode/opencode.json` (`OPENCODE_CONFIG_DIR` + `OPENCODE_DISABLE_PROJECT_CONFIG=1`, set in both the image and the template env vars), no permission is ever `ask`, `question` is denied, and planning selects the read-only `camelot-plan` agent with `--agent` — see `docs/agents/opencode.md`. Onboarding counts an installed keyless agent as completing the agent-key step
- An agent run is routed **only** on the result object it ends with — one JSON object per stage (`plan`|`question`; `pr`|`question`|`blocked`; `done`|`question`|`blocked`) defined in `Camelot.Runtime.OutputContract`, delivered via `--json-schema` (Claude Code, Antigravity), `--output-schema` (Codex) or the system prompt (Kimi, OpenCode, `raw_text`). Never add prose parsing (regexes, question phrases) to `OutputParser`/`TaskRunner`; an executing `pr_url` is accepted only for the project's own `github_owner`/`github_repo`, else the `camelot/task-<id>` branch lookup decides — see `docs/agent-output-contract.md`
- A project's `.camelot/rules/*.md` files are **not** auto-discovered: they only reach the agent when the stage's prompt template (`execution`, `pr_review`, `planning`) `@`-mentions them, and the CLI resolves the `@path` itself against the cloned repo — see `docs/guides/camelot-folder.md`

### Phoenix v1.8 Guidelines

- **Always** begin LiveView templates with `<Layouts.app flash={@flash} ...>` which wraps all inner content
- The `MyAppWeb.Layouts` module is aliased in the `my_app_web.ex` file
- Fix `current_scope` errors by moving routes to the proper `live_session` and passing `current_scope` as needed
- Phoenix v1.8 moved `<.flash_group>` to the `Layouts` module — **never** call it outside `layouts.ex`
- **Always** use the `<.icon name="hero-x-mark" class="w-5 h-5"/>` component for icons
- **Always** use the imported `<.input>` component for form inputs from `core_components.ex`

### JS and CSS Guidelines

- Use Tailwind CSS v4 with the new import syntax in `app.css` (no `tailwind.config.js` needed)
- **Never** use `@apply` when writing raw CSS
- Only `app.js` and `app.css` bundles are supported — import vendor deps, never use external `src`/`href`
- **Never** write inline `<script>` tags within templates

<!-- usage-rules-start -->

<!-- phoenix:elixir-start -->
## Elixir Guidelines

- Elixir lists **do not support index based access** — use `Enum.at`, pattern matching, or `List`
- You *must* bind the result of block expressions (`if`, `case`, `cond`) to a variable
- **Never** nest multiple modules in the same file
- **Never** use map access syntax (`changeset[:field]`) on structs — use `my_struct.field` or higher level APIs like `Ecto.Changeset.get_field/2`
- Don't use `String.to_atom/1` on user input (memory leak risk)
- Predicate function names should end in `?` — reserve `is_` prefix for guards
- Use `Task.async_stream/3` for concurrent enumeration with back-pressure (usually with `timeout: :infinity`)

## Mix Guidelines

- Read the docs before using tasks (`mix help task_name`)
- Debug test failures with `mix test test/my_test.exs` or `mix test --failed`
- `mix deps.clean --all` is **almost never needed**

## Test Guidelines

- **Always** use `start_supervised!/1` to start processes in tests
- **Avoid** `Process.sleep/1` and `Process.alive?/1` in tests — use `Process.monitor/1` and assert on `DOWN` messages, or `:sys.get_state/1` to synchronize
<!-- phoenix:elixir-end -->

<!-- phoenix:phoenix-start -->
## Phoenix Guidelines

- Remember `scope` blocks include an optional alias prefixed for all routes — be mindful to avoid duplicate module prefixes
- `Phoenix.View` is no longer included — don't use it
<!-- phoenix:phoenix-end -->

<!-- phoenix:ecto-start -->
## Ecto Guidelines

- **Always** preload associations in queries when accessed in templates
- Remember `import Ecto.Query` in `seeds.exs`
- `Ecto.Schema` fields use `:string` type even for `:text` columns
- `Ecto.Changeset.validate_number/2` does not support `:allow_nil`
- Use `Ecto.Changeset.get_field(changeset, :field)` to access changeset fields
- Fields set programmatically (e.g., `user_id`) must not be in `cast` calls
- **Always** use `mix ecto.gen.migration migration_name` to generate migrations
<!-- phoenix:ecto-end -->

<!-- phoenix:html-start -->
## Phoenix HTML Guidelines

- **Always** use `~H` or `.html.heex` files — **never** `~E`
- **Always** use `Phoenix.Component.form/1` and `Phoenix.Component.inputs_for/1` — **never** `Phoenix.HTML.form_for`
- **Always** use `to_form/2` for forms and access via `@form[:field]`
- **Always** add unique DOM IDs to key elements
- **Never** use `else if` or `elsif` — use `cond` or `case`
- Use `phx-no-curly-interpolation` for literal curly braces in HEEx
- HEEx class attrs: **always** use list `[...]` syntax for conditional classes
- **Never** use `<% Enum.each %>` — use `<%= for item <- @collection do %>`
- HEEx comments: `<%!-- comment --%>`
- Use `{...}` for attribute interpolation, `<%= ... %>` for block constructs in tag bodies
<!-- phoenix:html-end -->

<!-- phoenix:liveview-start -->
## Phoenix LiveView Guidelines

- **Never** use deprecated `live_redirect`/`live_patch` — use `<.link navigate={href}>` and `push_navigate`/`push_patch`
- **Avoid** LiveComponents unless strongly needed
- Name LiveViews with `Live` suffix (e.g., `AppWeb.WeatherLive`)

### LiveView Streams

- **Always** use streams for collections to avoid memory ballooning
- Set `phx-update="stream"` on the parent element with a DOM id
- Streams are not enumerable — refetch and re-stream with `reset: true` to filter
- Track counts via separate assigns; use Tailwind `hidden only:block` for empty states
- Re-stream items when updating assigns that affect streamed content
- **Never** use deprecated `phx-update="append"` or `phx-update="prepend"`

### LiveView JavaScript Interop

- Set `phx-update="ignore"` when a JS hook manages its own DOM
- **Always** provide a unique DOM id alongside `phx-hook`
- Use colocated JS hooks (`:type={Phoenix.LiveView.ColocatedHook}`) inside templates — names **must** start with `.`
- External hooks go in `assets/js/` and are passed to the `LiveSocket` constructor
- Use `push_event/3` to push events to client hooks; always return/rebind the socket

### LiveView Tests

- Use `Phoenix.LiveViewTest` and `LazyHTML` for assertions
- Drive form tests with `render_submit/2` and `render_change/2`
- **Always** reference key element IDs in tests — **never** test against raw HTML
- Test outcomes, not implementation details

### Form Handling

- **Always** use `to_form/2` assigned in the LiveView and `<.form for={@form}>` in the template
- **Never** pass a changeset directly to `<.form>` or access it in templates
- **Never** use `<.form let={f} ...>` — use `<.form for={@form} ...>`
<!-- phoenix:liveview-end -->

<!-- usage-rules-end -->
