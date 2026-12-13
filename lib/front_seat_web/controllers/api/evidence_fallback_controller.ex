defmodule FrontSeatWeb.Api.EvidenceFallbackController do
  @moduledoc """
  Turns `FrontSeat.Evidence` error tuples into the `/api` error shape
  (ADR-0020). Separate from `FrontSeatWeb.Api.FallbackController`: the
  error vocabulary here is evidence-specific, and none of it carries
  that controller's "never say which" 404-masking semantics — the
  run token already proved the caller is this task's own run.
  """

  use FrontSeatWeb, :controller

  alias FrontSeatWeb.Api.Error

  @spec call(Plug.Conn.t(), term()) :: Plug.Conn.t()
  def call(conn, {:error, :not_capturable}) do
    Error.send_error(
      conn,
      403,
      :container_execution_required,
      "Evidence capture requires this task to run in a container with a license that " <>
        "includes container_execution_env."
    )
  end

  def call(conn, {:error, :unsupported_content_type}) do
    validation_failed(conn, %{file: ["must be .webm, .png, .jpg or .jpeg"]})
  end

  def call(conn, {:error, :too_large}) do
    validation_failed(conn, %{file: ["exceeds the configured size limit"]})
  end

  def call(conn, {:error, :too_long}) do
    validation_failed(conn, %{file: ["exceeds the configured maximum video length"]})
  end

  def call(conn, {:error, :duration_unknown}) do
    validation_failed(conn, %{
      file: ["could not determine this video's duration — re-encode as a standard WebM and retry"]
    })
  end

  def call(conn, {:error, reason})
      when reason in [:reason_required, :reason_must_be_one_line, :reason_too_long] do
    validation_failed(conn, %{reason: [reason_message(reason)]})
  end

  def call(conn, {:error, :invalid_status}) do
    validation_failed(conn, %{status: ["invalid"]})
  end

  def call(conn, {:error, {:invalid_params, fields}}), do: validation_failed(conn, fields)

  def call(conn, {:error, %Ecto.Changeset{} = changeset}) do
    validation_failed(conn, Error.changeset_fields(changeset))
  end

  defp validation_failed(conn, fields) do
    Error.send_error(conn, 422, :validation_failed, "The request has invalid fields.", fields)
  end

  defp reason_message(:reason_required), do: "can't be blank"
  defp reason_message(:reason_must_be_one_line), do: "must be a single line"
  defp reason_message(:reason_too_long), do: "is too long"
end
