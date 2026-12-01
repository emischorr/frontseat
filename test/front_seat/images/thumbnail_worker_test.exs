defmodule FrontSeat.Images.ThumbnailWorkerTest do
  use FrontSeat.DataCase, async: false
  use Oban.Testing, repo: FrontSeat.Repo

  import FrontSeat.ImagesFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.ImageStore
  alias FrontSeat.Images
  alias FrontSeat.Images.ThumbnailWorker
  alias FrontSeat.Tasks

  describe "perform/1" do
    test "builds a thumbnail and records the result" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task, %{data: png_bytes(400, 100)})

      Tasks.subscribe_task(task.id)

      assert :ok = perform_job(ThumbnailWorker, %{image_id: image.id, task_id: task.id})

      updated = Images.get_image!(image.id)
      assert updated.status == :ready
      assert updated.width == 400
      assert updated.height == 100
      assert updated.thumbnail_key

      assert {:ok, thumb_data} = ImageStore.impl().get(updated.thumbnail_key)
      {:ok, thumb} = Image.from_binary(thumb_data)

      assert Image.height(thumb) <=
               Application.fetch_env!(:front_seat, :image_thumbnail_max_height_px)

      assert_received {:task_event, task_id, {:image_ready, image_id}}
      assert task_id == task.id
      assert image_id == image.id
    end

    test "resizes the original down when it exceeds the configured dimension cap" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task, %{data: png_bytes(50, 5000)})

      original_max = Application.get_env(:front_seat, :image_max_dimension_px)
      Application.put_env(:front_seat, :image_max_dimension_px, 1000)
      on_exit(fn -> Application.put_env(:front_seat, :image_max_dimension_px, original_max) end)

      assert :ok = perform_job(ThumbnailWorker, %{image_id: image.id, task_id: task.id})

      updated = Images.get_image!(image.id)
      assert updated.height == 1000

      assert {:ok, data} = ImageStore.impl().get(updated.storage_key)
      {:ok, resized} = Image.from_binary(data)
      assert Image.height(resized) == 1000
    end

    test "discards when the image row no longer exists" do
      %{task: task} = runnable_task_fixture()

      assert {:discard, :not_found} =
               perform_job(ThumbnailWorker, %{image_id: -1, task_id: task.id})
    end

    test "marks the image failed once attempts are exhausted" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task)

      # Corrupt the stored bytes so Image.from_binary/1 fails deterministically.
      :ok = ImageStore.impl().put(image.storage_key, "not an image", "image/png")

      job =
        ThumbnailWorker.new(%{"image_id" => image.id, "task_id" => task.id})
        |> Ecto.Changeset.apply_changes()
        |> Map.put(:attempt, 5)
        |> Map.put(:max_attempts, 5)

      assert {:error, _reason} = ThumbnailWorker.perform(job)
      assert Images.get_image!(image.id).status == :failed
    end
  end
end
