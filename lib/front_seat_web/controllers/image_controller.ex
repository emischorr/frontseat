defmodule FrontSeatWeb.ImageController do
  @moduledoc """
  Serves a task's attached images and thumbnails.

  Both actions derive the storage key from `Images.get_task_image!/2`,
  which raises unless `image_id` is actually attached to `id` — the
  same "trust nothing from the request beyond the ids, and check even
  those" posture as `FrontSeatWeb.TaskArtifactController`. A mismatch
  raises `Ecto.NoResultsError`, which Phoenix turns into a plain 404.
  """
  use FrontSeatWeb, :controller

  alias FrontSeat.ImageStore
  alias FrontSeat.Images

  @doc """
  Streams the original file.
  """
  def show(conn, %{"id" => task_id, "image_id" => image_id}) do
    image = Images.get_task_image!(task_id, image_id)
    send_image(conn, image.content_type, image.storage_key)
  end

  @doc """
  Streams the thumbnail — a 404 if processing hasn't produced one yet.
  """
  def thumbnail(conn, %{"id" => task_id, "image_id" => image_id}) do
    case Images.get_task_image!(task_id, image_id) do
      %{thumbnail_key: nil} -> send_resp(conn, 404, "")
      image -> send_image(conn, image.content_type, image.thumbnail_key)
    end
  end

  defp send_image(conn, content_type, storage_key) do
    case ImageStore.impl().get(storage_key) do
      {:ok, data} ->
        conn
        |> put_resp_content_type(content_type)
        |> send_resp(200, data)

      {:error, _reason} ->
        send_resp(conn, 404, "")
    end
  end
end
