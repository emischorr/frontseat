defmodule FrontSeat.ImagesTest do
  use FrontSeat.DataCase, async: true
  use Oban.Testing, repo: FrontSeat.Repo

  import FrontSeat.AccountsFixtures
  import FrontSeat.ImagesFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.ImageStore
  alias FrontSeat.Images
  alias FrontSeat.Images.ThumbnailWorker

  describe "attach_upload/4" do
    test "stores the file, attaches it, and enqueues thumbnailing" do
      %{task: task} = runnable_task_fixture()

      assert {:ok, image} =
               Images.attach_upload(admin_scope(), task, png_bytes(), "screenshot.png")

      assert image.filename == "screenshot.png"
      assert image.status == :pending
      assert image.storage_key == "#{task.project_id}/#{task.id}/screenshot.png"
      assert {:ok, _data} = ImageStore.impl().get(image.storage_key)

      assert_enqueued(
        worker: ThumbnailWorker,
        args: %{image_id: image.id, task_id: task.id}
      )
    end

    test "strips directory components from the filename" do
      %{task: task} = runnable_task_fixture()

      assert {:ok, image} =
               Images.attach_upload(admin_scope(), task, png_bytes(), "../../etc/passwd.png")

      assert image.filename == "passwd.png"
    end

    test "rejects an unsupported extension" do
      %{task: task} = runnable_task_fixture()

      assert {:error, :unsupported_content_type} =
               Images.attach_upload(admin_scope(), task, png_bytes(), "file.pdf")
    end

    test "rejects a file over the configured size cap" do
      %{task: task} = runnable_task_fixture()
      original_max = Application.get_env(:front_seat, :image_max_bytes)
      Application.put_env(:front_seat, :image_max_bytes, 10)
      on_exit(fn -> Application.put_env(:front_seat, :image_max_bytes, original_max) end)

      assert {:error, :too_large} =
               Images.attach_upload(admin_scope(), task, png_bytes(), "big.png")
    end

    test "rejects a second upload with a filename already attached" do
      %{task: task} = runnable_task_fixture()
      image_fixture(task, %{filename: "shot.png"})

      assert {:error, :duplicate_filename} =
               Images.attach_upload(admin_scope(), task, png_bytes(), "shot.png")
    end

    test "rejects a project member below edit rights" do
      %{task: task, project: project} = runnable_task_fixture()
      reporter = user_fixture()
      membership_fixture(project, reporter, :reporter)
      scope = user_scope_fixture(reporter)

      assert {:error, :unauthorized} =
               Images.attach_upload(scope, task, png_bytes(), "shot.png")
    end

    test "rejects attaching once the task has left Planning, even for an authorized scope" do
      %{task: task} = runnable_task_fixture()
      task = put_context!(task, %{state: :running})

      assert {:error, :invalid_state} =
               Images.attach_upload(admin_scope(), task, png_bytes(), "shot.png")
    end
  end

  describe "list_task_images/1" do
    test "lists only the task's own images, newest first" do
      %{task: task} = runnable_task_fixture()
      %{task: other_task} = runnable_task_fixture()

      older = image_fixture(task, %{filename: "a.png"})
      newer = image_fixture(task, %{filename: "b.png"})
      image_fixture(other_task, %{filename: "c.png"})

      assert Images.list_task_images(task.id) |> Enum.map(& &1.id) == [newer.id, older.id]
    end
  end

  describe "remove_from_task/3" do
    test "deletes the row and the stored bytes" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task)

      assert {:ok, _image} = Images.remove_from_task(admin_scope(), task, image.id)
      assert Images.list_task_images(task.id) == []
      assert {:error, _reason} = ImageStore.impl().get(image.storage_key)
    end

    test "returns an error for an image not attached to the task" do
      %{task: task} = runnable_task_fixture()

      assert {:error, :not_found} = Images.remove_from_task(admin_scope(), task, -1)
    end

    test "rejects a project member below edit rights" do
      %{task: task, project: project} = runnable_task_fixture()
      image = image_fixture(task)
      reporter = user_fixture()
      membership_fixture(project, reporter, :reporter)
      scope = user_scope_fixture(reporter)

      assert {:error, :unauthorized} = Images.remove_from_task(scope, task, image.id)
      assert Images.list_task_images(task.id) == [image]
    end

    test "rejects removing once the task has left Planning, even for an authorized scope" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task)
      task = put_context!(task, %{state: :running})

      assert {:error, :invalid_state} = Images.remove_from_task(admin_scope(), task, image.id)
      assert Images.list_task_images(task.id) == [image]
    end
  end

  describe "get_task_image!/2" do
    test "raises when the image isn't attached to that task" do
      %{task: task} = runnable_task_fixture()
      %{task: other_task} = runnable_task_fixture()
      image = image_fixture(other_task)

      assert_raise Ecto.NoResultsError, fn ->
        Images.get_task_image!(task.id, image.id)
      end
    end
  end

  describe "mark_processed/5 and mark_failed/1" do
    test "records processing results" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task)

      assert {:ok, updated} = Images.mark_processed(image.id, 100, 50, 1234, "thumb-key")
      assert updated.status == :ready
      assert updated.width == 100
      assert updated.height == 50
      assert updated.thumbnail_key == "thumb-key"
    end

    test "marks an image as failed" do
      %{task: task} = runnable_task_fixture()
      image = image_fixture(task)

      assert {:ok, updated} = Images.mark_failed(image.id)
      assert updated.status == :failed
    end
  end

  describe "stage_into_workspace/3" do
    test "copies attached images into .frontseat-task-data under a folder target" do
      %{task: task} = runnable_task_fixture(%{target: :folder})
      image_fixture(task, %{filename: "a.png"})
      image_fixture(task, %{filename: "b.png"})

      workspace_path =
        Path.join(Application.fetch_env!(:front_seat, :workspace_root), "stage-test-#{task.id}")

      File.mkdir_p!(workspace_path)

      assert :ok = Images.stage_into_workspace(task.id, task.target, workspace_path)

      assert File.regular?(Path.join([workspace_path, ".frontseat-task-data", "a.png"]))
      assert File.regular?(Path.join([workspace_path, ".frontseat-task-data", "b.png"]))
    end

    test "stages images into a worktree that already carries a committable .frontseat CLI config file" do
      %{task: task} = runnable_task_fixture(%{target: :folder})
      image_fixture(task, %{filename: "shot.png"})

      workspace_path =
        Path.join(
          Application.fetch_env!(:front_seat, :workspace_root),
          "stage-collision-test-#{task.id}"
        )

      File.mkdir_p!(workspace_path)
      File.write!(Path.join(workspace_path, ".frontseat"), ~s({"project": 1}))

      assert :ok = Images.stage_into_workspace(task.id, task.target, workspace_path)

      assert File.regular?(Path.join([workspace_path, ".frontseat-task-data", "shot.png"]))
      assert File.regular?(Path.join(workspace_path, ".frontseat"))
    end

    test "excludes .frontseat-task-data/ from git for a repo target, via a worktree" do
      workspace_root = Application.fetch_env!(:front_seat, :workspace_root)
      main_path = Path.join(workspace_root, "repo-test-#{System.unique_integer([:positive])}")
      File.mkdir_p!(main_path)
      {_, 0} = System.cmd("git", ["init", "--initial-branch=main", main_path])

      {_, 0} =
        System.cmd("git", [
          "-C",
          main_path,
          "-c",
          "user.name=Test",
          "-c",
          "user.email=test@localhost",
          "commit",
          "--allow-empty",
          "-m",
          "initial"
        ])

      worktree_path =
        Path.join(workspace_root, "worktree-test-#{System.unique_integer([:positive])}")

      {_, 0} =
        System.cmd("git", ["-C", main_path, "worktree", "add", "-b", "task-branch", worktree_path])

      %{task: task} = runnable_task_fixture()
      image_fixture(task, %{filename: "shot.png"})

      assert :ok = Images.stage_into_workspace(task.id, :repo, worktree_path)

      assert File.regular?(Path.join([worktree_path, ".frontseat-task-data", "shot.png"]))

      {exclude_path, 0} =
        System.cmd("git", ["-C", worktree_path, "rev-parse", "--git-path", "info/exclude"])

      exclude_path = exclude_path |> String.trim() |> Path.expand(worktree_path)
      assert File.read!(exclude_path) =~ ".frontseat-task-data/"
    end

    test "does not fail when the images directory can't be excluded from git" do
      # No `.git` here at all — `git rev-parse --git-path` fails, which
      # must only log, never fail the dispatch staging that already
      # succeeded.
      workspace_root = Application.fetch_env!(:front_seat, :workspace_root)

      workspace_path =
        Path.join(workspace_root, "no-git-test-#{System.unique_integer([:positive])}")

      File.mkdir_p!(workspace_path)

      %{task: task} = runnable_task_fixture()
      image_fixture(task, %{filename: "shot.png"})

      assert :ok = Images.stage_into_workspace(task.id, :repo, workspace_path)
      assert File.regular?(Path.join([workspace_path, ".frontseat-task-data", "shot.png"]))
    end
  end
end
