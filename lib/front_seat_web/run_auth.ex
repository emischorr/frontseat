defmodule FrontSeatWeb.RunAuth do
  @moduledoc """
  The `:run` pipeline's one gate (ADR-0020): verifies the per-run
  bearer token (`FrontSeat.Evidence.RunToken`), loads the task it
  names, and re-checks three things server-side — the authoritative
  half of what `FrontSeat.Runtime.TaskRunner` already checked before
  minting the token:

    1. `run_state == :executing` — the run this token names has not
       ended. Without this, a token would go on authorizing writes
       through Review and Done, since `target`/`execution_env` (what
       `capturable?/2` alone checks) never change after Planning.
    2. the token's `run_id` still matches `task.evidence_run_id` — the
       claim `FrontSeat.Evidence.start_run/1` regenerates on every
       dispatch. Without this, a token from an *earlier* run of this
       same task (rework, retry) would keep authorizing once the task
       is executing again, even though `run_state == :executing` is
       true for the wrong run.
    3. `FrontSeat.Evidence.capturable?/2` — a license can lapse
       mid-run.

  Deliberately separate from `FrontSeatWeb.ApiAuth`: this is not a
  human-issued personal access token, carries no `Scope`, and must not
  go through `:api_access` licensing.
  """

  import Plug.Conn

  alias FrontSeat.Evidence
  alias FrontSeat.Evidence.RunToken
  alias FrontSeat.Tasks
  alias FrontSeat.Tasks.Task
  alias FrontSeatWeb.Api.Error

  @doc """
  Plug: authenticates the run token and assigns `:run_task`. Missing,
  malformed, expired, run-mismatched, and "task is not currently
  capturable" are all the same 401 — mirroring
  `ApiAuth.authenticate_api_token/2`'s "never say which" posture, so a
  stale token can't be used to probe the task's current state.
  """
  @spec authenticate_run_token(Plug.Conn.t(), keyword()) :: Plug.Conn.t()
  def authenticate_run_token(conn, _opts) do
    with {:ok, token} <- bearer_token(conn),
         {:ok, task_id, run_id} <- RunToken.verify(token),
         %Task{run_state: :executing, evidence_run_id: ^run_id} = task <-
           Tasks.get_task(task_id),
         true <- Evidence.capturable?(task.target, task.execution_env) do
      assign(conn, :run_task, task)
    else
      _ ->
        conn
        |> put_resp_header("www-authenticate", ~s(Bearer realm="FrontSeat"))
        |> Error.send_error(401, :unauthorized, "Missing, invalid or expired run token.")
    end
  end

  defp bearer_token(conn) do
    with [header | _] <- get_req_header(conn, "authorization"),
         [scheme, token] <- String.split(header, " ", parts: 2),
         "bearer" <- String.downcase(scheme),
         token when token != "" <- String.trim(token) do
      {:ok, token}
    else
      _ -> :error
    end
  end
end
