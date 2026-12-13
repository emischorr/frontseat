defmodule FrontSeat.Evidence.RunToken do
  @moduledoc """
  Signs and verifies the per-run credential injected into a container
  task's exec env as `FRONTSEAT_TOKEN` (ADR-0020), so the task's own
  CLI calls back into `/api/v1/runs/*` with no human-issued personal
  access token. Stateless and self-verifying — no DB table, nothing to
  revoke early.

  Binds to a `run_id` (`FrontSeat.Evidence.start_run/1`'s freshly
  generated `task.evidence_run_id`), not just `task_id`: `task_id`
  alone is not run-scoped — it is static for the task's whole life, so
  a token minted for one run would otherwise go on validating for
  every later run of that same task (rework, retry) until `max_age`
  expired, even after the run it names has ended. `FrontSeatWeb.RunAuth`
  checks both `run_id` and `run_state == :executing` on every call,
  so a stale or leaked token stops working the moment either the run
  ends or a different run starts — not only after 24h.

  `FrontSeatWeb.Endpoint` is passed to `Phoenix.Token` only as the
  holder of `secret_key_base` — the same "atom as config key" shape
  `FrontSeat.PreviewGateway.DomainCheck` already uses elsewhere in
  `lib/front_seat/`, not a functional call into the web layer.
  """

  @token_salt "evidence run token"
  @prefix "fs_run_"
  @max_age_seconds 24 * 60 * 60

  @doc "Mints a run token naming `task_id` and bound to `run_id`."
  @spec sign(pos_integer(), String.t()) :: String.t()
  def sign(task_id, run_id) when is_binary(run_id) do
    payload = %{task_id: task_id, run_id: run_id}
    @prefix <> Phoenix.Token.sign(FrontSeatWeb.Endpoint, @token_salt, payload)
  end

  @doc """
  Verifies a run token, returning the task id and run id it names. Any
  failure (wrong prefix, bad signature, expired) is the same `:error`.
  """
  @spec verify(String.t()) :: {:ok, pos_integer(), String.t()} | {:error, term()}
  def verify(@prefix <> rest) do
    case Phoenix.Token.verify(FrontSeatWeb.Endpoint, @token_salt, rest, max_age: @max_age_seconds) do
      {:ok, %{task_id: task_id, run_id: run_id}} -> {:ok, task_id, run_id}
      {:ok, _legacy_payload} -> {:error, :invalid_token}
      {:error, reason} -> {:error, reason}
    end
  end

  def verify(_token), do: {:error, :invalid_token}
end
