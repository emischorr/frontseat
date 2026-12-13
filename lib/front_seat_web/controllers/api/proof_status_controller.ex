defmodule FrontSeatWeb.Api.ProofStatusController do
  @moduledoc """
  `PUT /api/v1/runs/proof_status` (ADR-0020) — sets the calling run's
  proof status and reason (`conn.assigns.run_task`, set by
  `FrontSeatWeb.RunAuth`).
  """

  use FrontSeatWeb, :controller

  alias FrontSeat.Evidence

  action_fallback FrontSeatWeb.Api.EvidenceFallbackController

  @statuses ~w(provided partial not_applicable)

  @spec update(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def update(%{assigns: %{run_task: task}} = conn, %{"status" => status, "reason" => reason})
      when status in @statuses do
    with {:ok, task} <- Evidence.set_proof_status(task, String.to_existing_atom(status), reason) do
      json(conn, %{data: %{proof_status: task.proof_status, proof_reason: task.proof_reason}})
    end
  end

  def update(_conn, %{"status" => status}) when status not in @statuses do
    {:error, {:invalid_params, %{status: ["must be one of: #{Enum.join(@statuses, ", ")}"]}}}
  end

  def update(_conn, _params), do: {:error, {:invalid_params, %{reason: ["is required"]}}}
end
