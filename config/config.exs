# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :ash,
  include_embedded_source_by_default?: false,
  default_page_type: :keyset,
  policies: [no_filter_static_forbidden_reads?: false],
  # Required since Ash 3.40: count string length in codepoints, matching
  # Postgres, so max_length bounds stored size (GHSA-cwjv-574p-59f6).
  default_string_length_count: :codepoints

# Magic links sign the user in on GET of the magic-link URL, with no
# intermediate "Sign In" button page (`require_interaction?` is unset on
# the strategy). This opts out of ash_authentication's warning about
# email clients pre-fetching GET links; the magic-link emails carry a
# single-use token so a pre-fetch consumes it, which is the accepted
# trade-off for removing the extra click.
config :ash_authentication,
  bypass_require_interaction_for_magic_link?: true

# Shared application cache (`Camelot.Cache`), node-local ETS.
#
# `gc_interval` is the generational rotation period: an entry can be
# evicted up to one generation early, which is only ever a cache miss
# and never a stale read. The size/memory ceilings bound the store on
# a small node; `gc_memory_check_interval` is how often they are
# checked, and only matters because one of them is set.
config :camelot, Camelot.Cache,
  gc_interval: to_timeout(hour: 1),
  gc_memory_check_interval: to_timeout(second: 30),
  max_size: 10_000,
  allocated_memory: 32_000_000

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :camelot, Camelot.Mailer, adapter: Swoosh.Adapters.Local

# Configure the endpoint
config :camelot, CamelotWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: CamelotWeb.ErrorHTML, json: CamelotWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Camelot.PubSub,
  live_view: [signing_salt: "VZXwbZtB"]

# Lifeline is not optional here. AshOban gives every scheduled action
# `unique: [period: :infinity, states: :incomplete]`, so a single job
# left in `executing` by a node that died blocks that worker from ever
# being enqueued again — silently, forever. That is exactly how GitHub
# issue sync died on the test cluster (orphan from 2026-07-01, no sync
# for two months). Pruner keeps the table from growing without bound;
# it had reached 300k rows / 172MB on a 1GB node.
#
# 30 minutes is far above any job's real runtime — every Oban job here
# returns promptly (dispatch hands off to a `TaskRunner` process, the
# rest are single HTTP round trips), so Lifeline can only ever catch a
# genuine orphan. Keep it that way: a job that can legitimately run
# past `rescue_after` will be rescued out from under itself, so put
# long work in a supervised process and raise this window if that ever
# stops being true.
#
# Pruner's `max_age` is in SECONDS, unlike Lifeline's `rescue_after`,
# which is milliseconds — hence the bare arithmetic rather than
# `to_timeout/1`.
config :camelot, Oban,
  repo: Camelot.Repo,
  queues: [default: 10, tasks: 5, github: 3, notifications: 5],
  plugins: [
    {Oban.Plugins.Cron, crontab: []},
    {Oban.Plugins.Lifeline, rescue_after: to_timeout(minute: 30)},
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60}
  ]

# Ahrefs Web Analytics is production-only — the snippet is rendered only
# when AHREFS_ANALYTICS_KEY is supplied at runtime (see config/runtime.exs).
config :camelot, :ahrefs, key: nil

# Attachment store for task file uploads. Overridden in
# config/runtime.exs alongside the runner backend. Dev/test default
# to Local (a temp directory), matching the LocalPort runner default.
config :camelot, :attachment_store, Camelot.Board.AttachmentStore.Local
config :camelot, :default_projects_dir, "~/projects"

config :camelot, :mail,
  from_name: "🏰 Camelot AI",
  from_address: "noreply@camelot.local"

# Live per-user model discovery (`Camelot.Agents.ModelDiscovery`).
#
# `ttl` memoises a provider's answer for a user+credential; `error_ttl`
# is deliberately short so a dead provider can't cost a request
# timeout on every board render, while a user who fixes their key
# recovers in a minute rather than an hour.
config :camelot, :model_discovery,
  ttl: to_timeout(hour: 1),
  error_ttl: to_timeout(minute: 1)

# Consecutive automatic PR fix re-dispatches (merge conflict / CI
# failure) before a task is left for human review. Set to `:infinity`
# to never give up (the attempt counter is still tracked). Overridable
# at runtime via PR_AUTO_FIX_MAX_ATTEMPTS.
config :camelot, :pr_auto_fix, max_attempts: 2

# How "Approve PR" merges the pull request on GitHub: `:squash`,
# `:merge` or `:rebase`. The repository must allow the chosen method,
# otherwise GitHub refuses the merge with HTTP 405. Overridable at
# runtime via PR_MERGE_METHOD.
config :camelot, :pr_merge, method: :squash

# Runner backend for agent CLI execution. Overridden in
# config/runtime.exs for prod. Dev/test default to LocalPort
# which preserves the legacy Port.open behaviour.
config :camelot, :runner,
  backend: Camelot.Runtime.Runner.LocalPort,
  docker_host: "unix:///var/run/docker.sock",
  global_max: 20,
  per_user_max: 2,
  networks: ["auto"],
  max_interrupt_requeues: 3,
  redeploy_wait_ms: 60_000,
  usage_limit_fallback_minutes: 60

# Usage-aware scheduling (`Camelot.Scheduling`). The estimate turns
# Camelot's own run time into weekly-usage points for credentials that
# only have a manual reading (Codex today); the duration fallback is
# used until an agent+stage has run enough sessions to have a p80.
config :camelot, :scheduling,
  minutes_per_percent: 30,
  duration_fallback_minutes: 30

# Global properties on every PostHog capture. `environment` keeps the
# test cluster and production apart (they share one PostHog project);
# `config/runtime.exs` resolves it from DEPLOYMENT_ENV, the same
# variable and the same unset default as the collector gateway, so only
# the production app ever reports itself as production.
# The internal-email pattern is a string, not a Regex: a release's
# sys.config cannot serialise a compiled regex.
config :camelot, :telemetry,
  environment: "dev",
  internal_email_pattern: "^t0hashvein.*@gmail\\.com$"

config :camelot, :token_signing_secret, "dev-only-signing-secret-change-in-prod"

config :camelot,
  magic_link_enabled: true,
  ecto_repos: [Camelot.Repo],
  generators: [timestamp_type: :utc_datetime],
  ash_domains: [
    Camelot.Accounts,
    Camelot.Projects,
    Camelot.Agents,
    Camelot.Board,
    Camelot.Prompts,
    Camelot.Settings,
    Camelot.Github
  ]

# Run-window and schedule times are stored in UTC and only converted
# for display (`Camelot.TimeZone`). The bundled IANA database is used
# as shipped: auto-updating needs an HTTP client tzdata does not
# depend on here and a writable data dir a release does not have.
config :elixir, :time_zone_database, Tzdata.TimeZoneDatabase

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  camelot: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ],
  docs: [
    args:
      ~w(js/docs.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [
    :request_id,
    :user_id,
    :project_id,
    :task_id,
    :recurrence_rule_id,
    :installation_id,
    :reason,
    :http_status
  ]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Analytics are best-effort and opt-in — disabled unless a real API key is
# supplied via POSTHOG_API_KEY at runtime (see config/runtime.exs).
config :posthog, enable: false, in_app_otp_apps: [:camelot]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  camelot: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),

    # Import environment specific config. This must remain at the bottom
    # of this file so it overrides the configuration defined above.
    cd: Path.expand("..", __DIR__)
  ]

config :tzdata, :autoupdate, :disabled

import_config "#{config_env()}.exs"
