[
  # ash_authentication specs still reference Ash.Resource.record/0, which
  # Ash no longer defines on OTP 29. Third-party; cannot be fixed downstream.
  ~r/Unknown type: Ash\.Resource\.record\/0/,
  # Mix isn't in the release runtime, so it's also not in dialyzer's PLT —
  # `use Mix.Task` flags `callback_info_missing`. Harmless: the task only
  # runs under `mix camelot.create_user` (or `bin/camelot eval`) in contexts
  # where Mix is actually loaded.
  {"lib/mix/tasks/camelot.create_user.ex", :callback_info_missing}
]
