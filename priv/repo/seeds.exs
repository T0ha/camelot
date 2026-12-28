# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# Inside the script, you can read and write to any of your
# repositories directly:
#
#     Camelot.Repo.insert!(%Camelot.SomeSchema{})
#
# We recommend using the bang functions (`insert!`, `update!`
# and so on) as they will fail if something goes wrong.

alias Camelot.Agents.Agent
alias Camelot.Agents.AntigravityDefaults
alias Camelot.Agents.ClaudeCodeDefaults
alias Camelot.Agents.CodexDefaults
alias Camelot.Agents.KimiDefaults
alias Camelot.Agents.OpenCodeDefaults
alias Camelot.Prompts.PromptTemplate

pr_url_pattern = "https://github\\.com/[^\\s]+/pull/(\\d+)"

question_phrases = [
  "could you",
  "can you",
  "please provide",
  "please clarify",
  "please specify",
  "what would",
  "which approach",
  "do you want",
  "would you like",
  "waiting for",
  "need more information",
  "let me know"
]

existing_templates = Ash.read!(Agent)

# Planning delivers a machine-readable decision via the CLI's
# `--json-schema` structured-output contract (see
# `Camelot.Agents.ClaudeCodeDefaults` and
# docs/planning-output-contract.md). The runner's Claude Code
# (ToolSearch build) does NOT expose ExitPlanMode in the headless tool
# registry, so the plan/question can't be recovered from a tool denial;
# instead the agent emits it via the injected `StructuredOutput` tool.
claude_code_available_models = [
  "claude-opus-5",
  "claude-sonnet-5",
  "claude-haiku-4-5-20251001"
]

claude_code_attrs = %{
  name: "Claude Code",
  executable: "claude",
  base_args: ["--output-format", "stream-json", "--verbose"],
  prompt_flag: "-p",
  tools_flag: "--allowedTools",
  model_flag: "--model",
  available_models: claude_code_available_models,
  models_probe: ClaudeCodeDefaults.models_probe(),
  default_model: "claude-sonnet-5",
  tools_separator: ",",
  permission_args_by_stage: ClaudeCodeDefaults.permission_args_by_stage(),
  internal_tools: ["EnterPlanMode", "ExitPlanMode"],
  env_vars: %{"CLAUDECODE" => "false"},
  parser: :claude_code_json,
  pr_url_pattern: pr_url_pattern,
  question_phrases: question_phrases,
  required_credential_kinds: ClaudeCodeDefaults.required_credential_kinds(),
  base_retry_delay_ms: 5_000,
  max_retries: 3
}

case Enum.find(existing_templates, &(&1.slug == "claude_code")) do
  nil ->
    Ash.create!(Agent, Map.put(claude_code_attrs, :slug, "claude_code"))

  template ->
    # Reconcile existing installs onto the structured-output contract.
    Ash.update!(template, claude_code_attrs)
end

# Codex is configured against the modern CLI (`codex exec`), which has
# no `--quiet` flag and no `--append-system-prompt` equivalent — see
# `Camelot.Agents.CodexDefaults`. Reconciled rather than
# create-if-missing, same as `claude_code` above, so an install seeded
# against the old CLI is repaired instead of left broken.
codex_attrs = %{
  name: "Codex",
  executable: "codex",
  base_args: CodexDefaults.base_args(),
  model_flag: "--model",
  # Verified by invocation, not documented by the CLI — and scoped to
  # the account the probe ran under, which is why it is the offline
  # fallback: `models_probe` asks OpenAI what the task creator's own
  # key may use and supersedes this list. `default_model` stays nil so
  # the CLI picks its own. See `CodexDefaults.available_models/0`.
  available_models: CodexDefaults.available_models(),
  models_probe: CodexDefaults.models_probe(),
  tools_separator: ",",
  permission_args_by_stage: CodexDefaults.permission_args_by_stage(),
  system_prompt_by_stage: CodexDefaults.system_prompt_by_stage(),
  output_schema_by_stage: CodexDefaults.output_schema_by_stage(),
  parser: CodexDefaults.parser(),
  pr_url_pattern: pr_url_pattern,
  question_phrases: CodexDefaults.question_phrases(),
  runner_image: CodexDefaults.runner_image(),
  required_credential_kinds: CodexDefaults.required_credential_kinds(),
  base_retry_delay_ms: 5_000,
  max_retries: 3
}

case Enum.find(existing_templates, &(&1.slug == "codex")) do
  nil ->
    Ash.create!(Agent, Map.put(codex_attrs, :slug, "codex"))

  template ->
    Ash.update!(template, codex_attrs)
end

# Google Antigravity CLI (`agy`): `-p` prompt like Claude Code, but no
# `--append-system-prompt`, so like Codex the stage system prompt is
# prepended to the prompt. See `Camelot.Agents.AntigravityDefaults`.
antigravity_attrs = %{
  name: "Antigravity",
  executable: "agy",
  base_args: AntigravityDefaults.base_args(),
  prompt_flag: AntigravityDefaults.prompt_flag(),
  model_flag: AntigravityDefaults.model_flag(),
  available_models: AntigravityDefaults.available_models(),
  default_model: AntigravityDefaults.default_model(),
  models_probe: AntigravityDefaults.models_probe(),
  tools_separator: ",",
  permission_args_by_stage: AntigravityDefaults.permission_args_by_stage(),
  system_prompt_by_stage: AntigravityDefaults.system_prompt_by_stage(),
  parser: AntigravityDefaults.parser(),
  pr_url_pattern: pr_url_pattern,
  question_phrases: AntigravityDefaults.question_phrases(),
  runner_image: AntigravityDefaults.runner_image(),
  required_credential_kinds: AntigravityDefaults.required_credential_kinds(),
  base_retry_delay_ms: 5_000,
  max_retries: 3
}

# Kimi Code runs headless under `-p --output-format stream-json`, with a
# read-only agent file for planning and the stage system prompt
# prepended to the prompt — see `Camelot.Agents.KimiDefaults`.
kimi_attrs = %{
  name: "Kimi Code",
  executable: KimiDefaults.executable(),
  base_args: KimiDefaults.base_args(),
  prompt_flag: KimiDefaults.prompt_flag(),
  model_flag: KimiDefaults.model_flag(),
  available_models: KimiDefaults.available_models(),
  models_probe: KimiDefaults.models_probe(),
  tools_separator: ",",
  permission_args_by_stage: KimiDefaults.permission_args_by_stage(),
  system_prompt_by_stage: KimiDefaults.system_prompt_by_stage(),
  output_schema_by_stage: KimiDefaults.output_schema_by_stage(),
  env_vars: KimiDefaults.env_vars(),
  parser: KimiDefaults.parser(),
  pr_url_pattern: pr_url_pattern,
  question_phrases: KimiDefaults.question_phrases(),
  runner_image: KimiDefaults.runner_image(),
  required_credential_kinds: KimiDefaults.required_credential_kinds(),
  base_retry_delay_ms: 5_000,
  max_retries: 3
}

# OpenCode runs keyless free models under `opencode run --standalone
# --format json`, with the read-only `camelot-plan` agent for planning
# and the stage system prompt prepended to the (positional) prompt —
# see `Camelot.Agents.OpenCodeDefaults`.
opencode_attrs = %{
  name: "OpenCode",
  executable: OpenCodeDefaults.executable(),
  base_args: OpenCodeDefaults.base_args(),
  prompt_flag: OpenCodeDefaults.prompt_flag(),
  model_flag: OpenCodeDefaults.model_flag(),
  available_models: OpenCodeDefaults.available_models(),
  default_model: OpenCodeDefaults.default_model(),
  models_probe: OpenCodeDefaults.models_probe(),
  tools_separator: ",",
  permission_args_by_stage: OpenCodeDefaults.permission_args_by_stage(),
  system_prompt_by_stage: OpenCodeDefaults.system_prompt_by_stage(),
  output_schema_by_stage: OpenCodeDefaults.output_schema_by_stage(),
  env_vars: OpenCodeDefaults.env_vars(),
  parser: OpenCodeDefaults.parser(),
  pr_url_pattern: pr_url_pattern,
  question_phrases: OpenCodeDefaults.question_phrases(),
  runner_image: OpenCodeDefaults.runner_image(),
  required_credential_kinds: OpenCodeDefaults.required_credential_kinds(),
  base_retry_delay_ms: 5_000,
  max_retries: 3
}

case Enum.find(existing_templates, &(&1.slug == "antigravity")) do
  nil ->
    Ash.create!(Agent, Map.put(antigravity_attrs, :slug, "antigravity"))

  template ->
    Ash.update!(template, antigravity_attrs)
end

case Enum.find(existing_templates, &(&1.slug == "kimi")) do
  nil ->
    Ash.create!(Agent, Map.put(kimi_attrs, :slug, "kimi"))

  template ->
    Ash.update!(template, kimi_attrs)
end

case Enum.find(existing_templates, &(&1.slug == "opencode")) do
  nil ->
    Ash.create!(Agent, Map.put(opencode_attrs, :slug, "opencode"))

  template ->
    Ash.update!(template, opencode_attrs)
end

existing = Ash.read!(PromptTemplate)

kimi_system_prompts = [
  {KimiDefaults.planning_system_prompt_slug(), "Kimi Planning System Prompt", KimiDefaults.planning_system_prompt()},
  {KimiDefaults.execution_system_prompt_slug(), "Kimi Execution System Prompt", KimiDefaults.execution_system_prompt()},
  {KimiDefaults.pr_system_prompt_slug(), "Kimi PR Review System Prompt", KimiDefaults.pr_system_prompt()}
]

for {slug, name, body} <- kimi_system_prompts,
    !Enum.any?(existing, &(&1.slug == slug and is_nil(&1.project_id) and is_nil(&1.user_id))) do
  Ash.create!(PromptTemplate, %{
    slug: slug,
    name: name,
    body: body,
    description: "Prepended to the prompt — Kimi Code has no --append-system-prompt flag."
  })
end

opencode_system_prompts = [
  {OpenCodeDefaults.planning_system_prompt_slug(), "OpenCode Planning System Prompt",
   OpenCodeDefaults.planning_system_prompt()},
  {OpenCodeDefaults.execution_system_prompt_slug(), "OpenCode Execution System Prompt",
   OpenCodeDefaults.execution_system_prompt()},
  {OpenCodeDefaults.pr_system_prompt_slug(), "OpenCode PR Review System Prompt", OpenCodeDefaults.pr_system_prompt()}
]

for {slug, name, body} <- opencode_system_prompts,
    !Enum.any?(existing, &(&1.slug == slug and is_nil(&1.project_id) and is_nil(&1.user_id))) do
  Ash.create!(PromptTemplate, %{
    slug: slug,
    name: name,
    body: body,
    description: "Prepended to the prompt — OpenCode has no system-prompt flag."
  })
end

if !Enum.any?(existing, &(&1.slug == "planning" and is_nil(&1.project_id))) do
  Ash.create!(PromptTemplate, %{
    slug: "planning",
    name: "Planning Prompt",
    body: "Task: {{title}}\nDescription: {{description}}"
  })
end

if !Enum.any?(existing, &(&1.slug == "execution" and is_nil(&1.project_id))) do
  Ash.create!(PromptTemplate, %{
    slug: "execution",
    name: "Execution Prompt",
    body: "Task: {{title}}\nDescription: {{description}}\nPlan: {{plan}}"
  })
end

# The migration that adds the `antigravity` row seeds these too; this
# keeps a database built from `seeds.exs` alone in step with it.
[
  {AntigravityDefaults.planning_system_prompt_slug(), "Antigravity Planning System Prompt",
   AntigravityDefaults.planning_system_prompt()},
  {AntigravityDefaults.execution_system_prompt_slug(), "Antigravity Execution System Prompt",
   AntigravityDefaults.execution_system_prompt()},
  {AntigravityDefaults.pr_system_prompt_slug(), "Antigravity PR Review System Prompt",
   AntigravityDefaults.pr_system_prompt()}
]
|> Enum.reject(fn {slug, _name, _body} ->
  Enum.any?(existing, &(&1.slug == slug and is_nil(&1.project_id) and is_nil(&1.user_id)))
end)
|> Enum.each(fn {slug, name, body} ->
  Ash.create!(PromptTemplate, %{slug: slug, name: name, body: body})
end)
