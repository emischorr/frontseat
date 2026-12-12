defmodule FrontSeat.Images do
  @moduledoc """
  Image attachments on a task. Ownership runs entirely through the
  `task_images` join table (`FrontSeat.Images.TaskImage`) — `Image`
  itself carries no `task_id`, which is what lets Ecto enforce the
  foreign key without a polymorphic `owner_type`/`owner_id` pair.

  An upload is stored and attached in one step (`attach_upload/4`);
  there is no path that lets one `Image` end up attached to more than
  one task, so removal (`remove_from_task/3`) always deletes the
  underlying bytes too — there is never another owner to orphan.

  Both mutating calls authorize with `Policy.authorize(scope, :edit_task, task)`
  — the same check `FrontSeat.Tasks.update_task/3` makes — and additionally
  require `task.state == :planning` for every role, not only the
  reporter rule `Policy` already enforces: attachments are designed to
  change only before a run starts, since that's the one moment
  `FrontSeat.Runtime.TaskRunner` hasn't yet staged anything into a
  workspace.

  Thumbnailing (`FrontSeat.Images.ThumbnailWorker`) runs after the
  fact: `attach_upload/4` only validates and stores the original, so
  the request it's called from never blocks on image processing.
  `stage_into_workspace/3` reads the original directly and does not
  wait on it either — a dispatch that races the thumbnail job still
  gets the file the agent needs.
  """

  import Ecto.Query

  require Logger

  alias FrontSeat.Accounts.Policy
  alias FrontSeat.Accounts.Scope
  alias FrontSeat.Git
  alias FrontSeat.ImageStore
  alias FrontSeat.Images.Image
  alias FrontSeat.Images.TaskImage
  alias FrontSeat.Images.ThumbnailWorker
  alias FrontSeat.Repo
  alias FrontSeat.Tasks.Task

  @allowed_extensions ~w(.jpg .jpeg .png .gif)
  @content_types %{
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".png" => "image/png",
    ".gif" => "image/gif"
  }

  @doc """
  All images attached to a task, newest first.
  """
  @spec list_task_images(pos_integer()) :: [Image.t()]
  def list_task_images(task_id) do
    # `:id` as the tiebreaker: two images attached in the same request
    # (or the same wall-clock second) would otherwise sort arbitrarily.
    task_id
    |> task_images_query()
    |> order_by(desc: :inserted_at, desc: :id)
    |> Repo.all()
  end

  @doc """
  Stores an uploaded file's bytes and attaches it to `task` in one
  step, then enqueues the thumbnail job. `filename` is the client's
  original filename, kept verbatim (modulo stripping any directory
  component) because the agent will be told to look for it by name.

  Content type is derived from the validated extension rather than
  trusted from the upload entry — the client's reported type is only
  a hint.
  """
  @spec attach_upload(Scope.t(), Task.t(), binary(), String.t()) ::
          {:ok, Image.t()} | {:error, term()}
  def attach_upload(scope, %Task{} = task, data, filename) do
    filename = Path.basename(filename)
    extension = filename |> Path.extname() |> String.downcase()

    with :ok <- Policy.authorize(scope, :edit_task, task),
         :ok <- validate_planning_state(task),
         :ok <- validate_extension(extension),
         :ok <- validate_size(byte_size(data)),
         :ok <- validate_unique_filename(task.id, filename) do
      do_attach_upload(task, data, filename, @content_types[extension])
    end
  end

  @doc """
  Detaches an image from a task and deletes it — the row, the
  original, and the thumbnail (if processed). No-op-safe to call
  twice: a second call finds nothing attached and returns `:error`.
  """
  @spec remove_from_task(Scope.t(), Task.t(), pos_integer()) ::
          {:ok, Image.t()} | {:error, term()}
  def remove_from_task(scope, %Task{} = task, image_id) do
    with :ok <- Policy.authorize(scope, :edit_task, task),
         :ok <- validate_planning_state(task) do
      case fetch_task_image(task.id, image_id) do
        nil ->
          {:error, :not_found}

        %Image{} = image ->
          Repo.delete!(image)
          ImageStore.impl().delete(image.storage_key)
          if image.thumbnail_key, do: ImageStore.impl().delete(image.thumbnail_key)
          {:ok, image}
      end
    end
  end

  @doc """
  Fetches an image by id, raising unless it is actually attached to
  `task_id` — the authorization check for `FrontSeatWeb.ImageController`,
  which must never serve bytes for an id/task pair the request didn't
  prove belong together.
  """
  @spec get_task_image!(pos_integer(), pos_integer()) :: Image.t()
  def get_task_image!(task_id, image_id) do
    fetch_task_image(task_id, image_id) || raise Ecto.NoResultsError, queryable: Image
  end

  @doc """
  Fetches an image by id alone — for `FrontSeat.Images.ThumbnailWorker`
  and `FrontSeatWeb.TaskLive`'s `{:image_ready, image_id}` handler,
  both already scoped to the right task by the message/job that named
  the id.
  """
  @spec get_image!(pos_integer()) :: Image.t()
  def get_image!(id), do: Repo.get!(Image, id)

  @doc """
  Records the result of thumbnail processing. Called by
  `FrontSeat.Images.ThumbnailWorker` once it has resized the original
  (if it was over the configured dimension cap) and built the
  thumbnail.
  """
  @spec mark_processed(pos_integer(), pos_integer(), pos_integer(), pos_integer(), String.t()) ::
          {:ok, Image.t()} | {:error, Ecto.Changeset.t()}
  def mark_processed(image_id, width, height, byte_size, thumbnail_key) do
    Image
    |> Repo.get!(image_id)
    |> Ecto.Changeset.change(
      width: width,
      height: height,
      byte_size: byte_size,
      thumbnail_key: thumbnail_key,
      status: :ready
    )
    |> Repo.update()
  end

  @doc """
  Marks an image's processing as permanently failed — called once
  `FrontSeat.Images.ThumbnailWorker` has exhausted its retries, so the
  UI can stop showing it as pending.
  """
  @spec mark_failed(pos_integer()) :: {:ok, Image.t()} | {:error, Ecto.Changeset.t()}
  def mark_failed(image_id) do
    Image
    |> Repo.get!(image_id)
    |> Ecto.Changeset.change(status: :failed)
    |> Repo.update()
  end

  @doc """
  Copies every image attached to a task into
  `<workspace_path>/.frontseat-task-data/`, preserving the original
  filename — a generic, task-scoped drop point (future kinds, e.g.
  videos or other proof-of-work evidence, land here too) named
  distinctly from the committable `.frontseat` CLI config file
  (ADR-0018, `docs/cli.md`) so a repository that already has one — a
  plain file, not a directory — doesn't collide with it. Runs on every
  dispatch (`FrontSeat.Runtime.TaskRunner`), so it is idempotent by
  construction — the same bytes land at the same path whether the
  worktree is fresh or being reused. For `:repo` targets, also tries
  to keep that directory out of `git status` (`.git/info/exclude`,
  worktree-local — the repo's own tracked `.gitignore` is never
  touched) — best-effort only: the files the agent actually needs are
  already on disk by that point, so a failure here only logs a
  warning rather than failing the dispatch over a cosmetic concern.
  """
  @spec stage_into_workspace(pos_integer(), Task.target(), String.t()) :: :ok | {:error, term()}
  def stage_into_workspace(task_id, target, workspace_path) do
    with :ok <- task_id |> list_task_images() |> stage_all(workspace_path) do
      if target == :repo, do: exclude_from_git(workspace_path)
      :ok
    end
  end

  ## Queries

  defp task_images_query(task_id) do
    from i in Image,
      join: ti in TaskImage,
      on: ti.image_id == i.id,
      where: ti.task_id == ^task_id,
      select: i
  end

  defp fetch_task_image(task_id, image_id) do
    task_id
    |> task_images_query()
    |> where([i], i.id == ^image_id)
    |> Repo.one()
  end

  ## Upload

  defp validate_planning_state(%Task{state: :planning}), do: :ok
  defp validate_planning_state(%Task{}), do: {:error, :invalid_state}

  defp validate_extension(extension) do
    if extension in @allowed_extensions, do: :ok, else: {:error, :unsupported_content_type}
  end

  defp validate_size(byte_size) do
    max = Application.fetch_env!(:front_seat, :image_max_bytes)
    if byte_size <= max, do: :ok, else: {:error, :too_large}
  end

  defp validate_unique_filename(task_id, filename) do
    query = task_id |> task_images_query() |> where([i], i.filename == ^filename)

    if Repo.exists?(query), do: {:error, :duplicate_filename}, else: :ok
  end

  defp do_attach_upload(task, data, filename, content_type) do
    storage_key = "#{task.project_id}/#{task.id}/#{filename}"

    Repo.transaction(fn ->
      with :ok <- ImageStore.impl().put(storage_key, data, content_type),
           {:ok, image} <- insert_image(storage_key, filename, content_type, byte_size(data)),
           {:ok, _task_image} <- insert_task_image(task.id, image.id),
           {:ok, _job} <- enqueue_thumbnail(image.id, task.id) do
        image
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp insert_image(storage_key, filename, content_type, byte_size) do
    %Image{}
    |> Ecto.Changeset.change(
      storage_key: storage_key,
      filename: filename,
      content_type: content_type,
      byte_size: byte_size,
      status: :pending
    )
    |> Repo.insert()
  end

  defp insert_task_image(task_id, image_id) do
    %TaskImage{}
    |> Ecto.Changeset.change(task_id: task_id, image_id: image_id)
    |> Repo.insert()
  end

  defp enqueue_thumbnail(image_id, task_id) do
    %{image_id: image_id, task_id: task_id} |> ThumbnailWorker.new() |> Oban.insert()
  end

  ## Workspace staging

  defp stage_all(images, workspace_path) do
    Enum.reduce_while(images, :ok, fn image, :ok ->
      case stage_one(image, workspace_path) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp stage_one(image, workspace_path) do
    dest_dir = Path.join(workspace_path, ".frontseat-task-data")

    with {:ok, data} <- ImageStore.impl().get(image.storage_key),
         :ok <- File.mkdir_p(dest_dir) do
      File.write(Path.join(dest_dir, image.filename), data)
    end
  end

  # `info/exclude` is shared across a repo's worktrees (git resolves it
  # against the common git dir), unlike the repo's own tracked
  # `.gitignore` — `--git-path` is what lets this work the same way
  # whether `workspace_path` is a plain checkout or a worktree. Logs
  # and moves on rather than returning an error: nothing the agent
  # needs depends on this succeeding.
  defp exclude_from_git(workspace_path) do
    result =
      with {:ok, output} <- Git.git(workspace_path, ["rev-parse", "--git-path", "info/exclude"]) do
        output
        |> String.trim()
        |> Path.expand(workspace_path)
        |> ensure_excluded(".frontseat-task-data/")
      end

    case result do
      :ok ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "could not exclude .frontseat-task-data from git at #{workspace_path}: " <>
            "#{inspect(reason)} — it may show up in `git status`"
        )
    end
  end

  defp ensure_excluded(exclude_path, line) do
    contents =
      case File.read(exclude_path) do
        {:ok, contents} -> contents
        {:error, :enoent} -> ""
      end

    if line in String.split(contents, "\n") do
      :ok
    else
      File.mkdir_p!(Path.dirname(exclude_path))
      separator = if contents == "" or String.ends_with?(contents, "\n"), do: "", else: "\n"
      File.write(exclude_path, contents <> separator <> line <> "\n")
    end
  end
end
