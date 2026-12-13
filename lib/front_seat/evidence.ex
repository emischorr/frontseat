defmodule FrontSeat.Evidence do
  @moduledoc """
  Best-effort proof-of-work for container-executed tasks (ADR-0020).
  Optional, never a gate: every function here either stores a file the
  agent chose to capture, or records the one-line proof status an
  execute run ends with — nothing here blocks a run on its own
  failure.

  Scope is fixed: only `task.target == :repo and task.execution_env ==
  :container`, since capture needs the sandboxing a devcontainer gives
  and `capturable?/2` is this module's one gate function — re-checked
  at every call site (dispatch-time credential minting in
  `FrontSeat.Runtime.TaskRunner`, and again server-side in
  `FrontSeatWeb.RunAuth` on every API call), never cached, because a
  license that lapses mid-run must stop new evidence/status writes
  even though the run keeps executing.

  Evidence and proof status share one lifetime: only the latest run's
  are ever valid. `clear_task_evidence/1` is the reset point both
  `start_run/1` (dispatch) and every teardown path (cancel, reject,
  approve, abandon) call, so neither can outlive the run (or container)
  that produced it. `start_run/1` additionally mints a fresh
  `task.evidence_run_id` — the claim `FrontSeat.Evidence.RunToken`
  binds to — so a token from an earlier run of this same task (rework,
  retry) stops authorizing the moment a new run starts, not only once
  its own `max_age` expires.
  """

  import Ecto.Query

  alias FrontSeat.Evidence.Attachment
  alias FrontSeat.Evidence.WebmDuration
  alias FrontSeat.EvidenceStore
  alias FrontSeat.License
  alias FrontSeat.Repo
  alias FrontSeat.Tasks
  alias FrontSeat.Tasks.Task

  @allowed_extensions ~w(.webm .png .jpg .jpeg)
  @content_types %{
    ".webm" => "video/webm",
    ".png" => "image/png",
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg"
  }
  @proof_statuses [:provided, :partial, :not_applicable]
  @no_evidence_reason "no evidence reported for this run"
  @ineligible_reason "task does not run in a container — evidence capture is unavailable"
  @max_reason_length 280

  @doc """
  Whether a task's execution shape allows evidence capture at all —
  the one gate this whole module enforces. Re-checked, never cached:
  a license grant can lapse between dispatch and an in-run API call.
  """
  @spec capturable?(Task.target(), Task.execution_env()) :: boolean()
  def capturable?(:repo, :container), do: License.feature_enabled?(:container_execution_env)
  def capturable?(_target, _execution_env), do: false

  @doc "All evidence attached to a task, in capture order."
  @spec list_task_evidence(pos_integer()) :: [Attachment.t()]
  def list_task_evidence(task_id) do
    Attachment
    |> where([e], e.task_id == ^task_id)
    |> order_by(asc: :inserted_at, asc: :id)
    |> Repo.all()
  end

  @doc """
  Validates and stores one evidence file for `task`. `opts` takes
  `:caption` and `:criterion`, both optional free text — an acceptance
  criterion is prose inside `Task.spec`, not a row to reference by id.
  """
  @spec add_evidence(Task.t(), binary(), String.t(), keyword()) ::
          {:ok, Attachment.t()} | {:error, term()}
  def add_evidence(%Task{} = task, data, filename, opts \\ []) do
    filename = Path.basename(filename)
    extension = filename |> Path.extname() |> String.downcase()

    with :ok <- check_capturable(task),
         :ok <- validate_extension(extension),
         :ok <- validate_size(byte_size(data)),
         :ok <- validate_duration(extension, data) do
      store_and_insert(task, data, filename, Map.fetch!(@content_types, extension), opts)
    end
  end

  @doc """
  Records this run's proof status and its one-line reason — the pair
  the agent reports explicitly, as opposed to the dispatch-time
  default `clear_task_evidence/1` writes.
  """
  @spec set_proof_status(Task.t(), Task.proof_status(), String.t()) ::
          {:ok, Task.t()} | {:error, term()}
  def set_proof_status(%Task{} = task, status, reason) do
    with :ok <- check_capturable(task),
         :ok <- validate_status(status),
         {:ok, reason} <- validate_reason(reason) do
      Tasks.set_proof_status(task, status, reason)
    end
  end

  @doc """
  Clears a task's evidence — rows and bytes — resets proof status to
  this run's default, and invalidates any run token outstanding for
  it (`evidence_run_id: nil`). Called at every teardown path — see the
  moduledoc.
  """
  @spec clear_task_evidence(Task.t()) :: :ok
  def clear_task_evidence(%Task{} = task) do
    {:ok, _task} = reset(task, nil)
    :ok
  end

  @doc """
  Starts a fresh evidence-reporting window for a run about to dispatch
  (ADR-0020): clears any evidence left over from a previous run of
  this task, then mints a new `evidence_run_id` —
  `FrontSeat.Evidence.RunToken`'s binding claim — so a token minted
  for this run stops authorizing the instant a *different* run starts,
  without waiting out the token's own `max_age`. Returns the task with
  the fresh id set, for the caller to sign the token against.
  """
  @spec start_run(Task.t()) :: {:ok, Task.t()}
  def start_run(%Task{} = task) do
    reset(task, generate_run_id())
  end

  defp reset(task, run_id) do
    task.id |> list_task_evidence() |> Enum.each(&delete_attachment/1)
    Tasks.reset_evidence(task, :not_applicable, default_reason(task), run_id)
  end

  defp generate_run_id, do: 16 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  ## Storage

  defp store_and_insert(task, data, filename, content_type, opts) do
    key = storage_key(task, filename)

    Repo.transaction(fn ->
      with :ok <- EvidenceStore.impl().put(key, data, content_type),
           {:ok, attachment} <-
             insert_attachment(task.id, key, filename, content_type, byte_size(data), opts) do
        attachment
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # Unlike Images, filenames are not unique per task (an agent may
  # capture "screenshot.png" more than once in one run) — the random
  # prefix is what keeps storage keys from colliding.
  defp storage_key(%Task{project_id: project_id, id: task_id}, filename) do
    prefix = 4 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
    "#{project_id}/#{task_id}/#{prefix}-#{filename}"
  end

  defp insert_attachment(task_id, storage_key, filename, content_type, byte_size, opts) do
    %Attachment{}
    |> Ecto.Changeset.change(
      task_id: task_id,
      storage_key: storage_key,
      filename: filename,
      content_type: content_type,
      byte_size: byte_size,
      caption: opts[:caption],
      criterion: opts[:criterion]
    )
    |> Repo.insert()
  end

  defp delete_attachment(%Attachment{} = attachment) do
    Repo.delete(attachment)
    EvidenceStore.impl().delete(attachment.storage_key)
  end

  ## Validation

  defp check_capturable(%Task{target: target, execution_env: execution_env}) do
    if capturable?(target, execution_env), do: :ok, else: {:error, :not_capturable}
  end

  defp validate_extension(extension) do
    if extension in @allowed_extensions, do: :ok, else: {:error, :unsupported_content_type}
  end

  defp validate_size(byte_size) do
    max = Application.fetch_env!(:front_seat, :evidence_max_bytes)
    if byte_size <= max, do: :ok, else: {:error, :too_large}
  end

  # Images have no duration to cap; only .webm is checked.
  defp validate_duration(".webm", data) do
    max = Application.fetch_env!(:front_seat, :evidence_max_video_duration_s)

    case WebmDuration.seconds(data) do
      {:ok, seconds} when seconds <= max -> :ok
      {:ok, _too_long} -> {:error, :too_long}
      {:error, :duration_unknown} -> {:error, :duration_unknown}
    end
  end

  defp validate_duration(_extension, _data), do: :ok

  defp validate_status(status) when status in @proof_statuses, do: :ok
  defp validate_status(_status), do: {:error, :invalid_status}

  defp validate_reason(reason) when is_binary(reason) do
    trimmed = String.trim(reason)

    cond do
      trimmed == "" -> {:error, :reason_required}
      String.contains?(trimmed, "\n") -> {:error, :reason_must_be_one_line}
      String.length(trimmed) > @max_reason_length -> {:error, :reason_too_long}
      true -> {:ok, trimmed}
    end
  end

  defp validate_reason(_reason), do: {:error, :reason_required}

  defp default_reason(%Task{target: target, execution_env: execution_env}) do
    if capturable?(target, execution_env), do: @no_evidence_reason, else: @ineligible_reason
  end
end
