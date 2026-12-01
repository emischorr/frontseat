defmodule FrontSeat.Images.ThumbnailWorker do
  @moduledoc """
  Resizes an uploaded image's original down to `image_max_dimension_px`
  if it's over that cap, and builds a thumbnail capped at
  `image_thumbnail_max_height_px` tall. Runs in Oban (queue `:images`)
  so the upload request that enqueues it never waits on libvips.

  `FrontSeat.Images.attach_upload/3` stores the original synchronously
  and only defers this — a dispatch that stages the image into a
  workspace before this job runs still gets a usable file, just not
  yet capped to the configured dimension.
  """

  use Oban.Worker, queue: :images, max_attempts: 5

  alias FrontSeat.ImageStore
  alias FrontSeat.Images
  alias FrontSeat.Tasks

  # Wide enough that it never binds against the `height:` option below —
  # both thumbnail calls rely on `fit: :contain` to let the smaller of
  # the two constraints (here, always height) decide the scale.
  @thumbnail_width_ceiling 10_000

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"image_id" => image_id, "task_id" => task_id}} = job) do
    case process(image_id) do
      :ok ->
        Phoenix.PubSub.broadcast(
          FrontSeat.PubSub,
          Tasks.task_topic(task_id),
          {:task_event, task_id, {:image_ready, image_id}}
        )

      {:error, :not_found} ->
        {:discard, :not_found}

      {:error, reason} ->
        if job.attempt >= job.max_attempts, do: Images.mark_failed(image_id)
        {:error, reason}
    end
  end

  defp process(image_id) do
    with {:ok, image} <- fetch_image(image_id),
         {:ok, data} <- ImageStore.impl().get(image.storage_key),
         {:ok, source} <- Image.from_binary(data),
         extension = Path.extname(image.filename),
         {:ok, {original, original_data}} <-
           cap_original(source, data, image.storage_key, extension),
         {:ok, thumbnail_key} <- build_thumbnail(original, image.storage_key, extension) do
      Images.mark_processed(
        image_id,
        Image.width(original),
        Image.height(original),
        byte_size(original_data),
        thumbnail_key
      )

      :ok
    end
  end

  defp fetch_image(image_id) do
    {:ok, Images.get_image!(image_id)}
  rescue
    Ecto.NoResultsError -> {:error, :not_found}
  end

  # Resizes the original down to the configured cap, in place, if it's
  # over it in either dimension, overwriting the stored original.
  # Returns the (possibly resized) in-memory image plus its bytes —
  # `build_thumbnail/3` derives from this result rather than re-reading
  # storage, so the thumbnail always matches what ends up stored.
  defp cap_original(image, data, storage_key, extension) do
    max_dimension = Application.fetch_env!(:front_seat, :image_max_dimension_px)

    if Image.width(image) > max_dimension or Image.height(image) > max_dimension do
      with {:ok, resized} <-
             Image.thumbnail(image, max_dimension, height: max_dimension, fit: :contain),
           {:ok, resized_data} <- Image.write(resized, :memory, suffix: extension),
           :ok <- ImageStore.impl().put(storage_key, resized_data, content_type_for(extension)) do
        {:ok, {resized, resized_data}}
      end
    else
      {:ok, {image, data}}
    end
  end

  defp build_thumbnail(image, storage_key, extension) do
    thumbnail_max_height = Application.fetch_env!(:front_seat, :image_thumbnail_max_height_px)
    thumbnail_key = Path.join(Path.dirname(storage_key), "thumb-#{Path.basename(storage_key)}")

    with {:ok, thumbnail} <-
           Image.thumbnail(image, @thumbnail_width_ceiling,
             height: thumbnail_max_height,
             fit: :contain
           ),
         {:ok, data} <- Image.write(thumbnail, :memory, suffix: extension),
         :ok <- ImageStore.impl().put(thumbnail_key, data, content_type_for(extension)) do
      {:ok, thumbnail_key}
    end
  end

  defp content_type_for(".jpg"), do: "image/jpeg"
  defp content_type_for(".jpeg"), do: "image/jpeg"
  defp content_type_for(".png"), do: "image/png"
  defp content_type_for(".gif"), do: "image/gif"
end
