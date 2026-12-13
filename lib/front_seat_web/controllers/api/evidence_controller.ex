defmodule FrontSeatWeb.Api.EvidenceController do
  @moduledoc """
  `POST /api/v1/runs/evidence` (ADR-0020) — stores one evidence file
  for the calling run's task (`conn.assigns.run_task`, set by
  `FrontSeatWeb.RunAuth`). Thin: parses the multipart body and calls
  `FrontSeat.Evidence.add_evidence/4`.
  """

  use FrontSeatWeb, :controller

  alias FrontSeat.Evidence

  action_fallback FrontSeatWeb.Api.EvidenceFallbackController

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t() | {:error, term()}
  def create(%{assigns: %{run_task: task}} = conn, %{"file" => %Plug.Upload{} = upload} = params) do
    opts =
      [caption: params["caption"], criterion: params["criterion"]]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    with {:ok, data} <- File.read(upload.path),
         {:ok, attachment} <- Evidence.add_evidence(task, data, upload.filename, opts) do
      conn
      |> put_status(:created)
      |> json(%{data: %{id: attachment.id, filename: attachment.filename}})
    end
  end

  def create(_conn, _params), do: {:error, {:invalid_params, %{file: ["is required"]}}}
end
