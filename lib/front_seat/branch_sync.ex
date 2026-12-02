defmodule FrontSeat.BranchSync do
  @moduledoc """
  Keeps a Review task honest about the remote: whether its branch has
  fallen behind, and — on the human's click — a rebase to catch up.

  Two refs can leave the branch behind, and only one is checked per
  task:

  - the branch's **own remote copy** (`origin/<branch>`), when one
    exists. Commits there that the worktree lacks are what make the
    finalizer's push fail, so this one wins.
  - otherwise the repository's **default branch**. The task branch was
    never pushed, so replaying it onto the new tip rewrites nothing
    anybody has seen.

  The default branch is deliberately *not* offered once the task branch
  is on the remote: rebasing onto it would rewrite published commits and
  the next push would be rejected for exactly that.

  Both jobs run in a supervised worker holding the task's
  `{task_id, :sync}` live-run slot, so there is one per task and it
  survives every browser tab closing. The result is persisted on the
  task (`FrontSeat.Tasks.BranchSync`); the running state is the slot.
  Progress arrives on the task topic as `{:branch_sync, status}`.

  A check is read-only apart from the fetch. A rebase commits the
  worktree's remainder first — the same commit finalization would make —
  and aborts on any conflict, leaving the branch as it was: resolving a
  conflict is the agent's job, reached through Request changes.
  """

  require Logger

  alias FrontSeat.Accounts.Policy
  alias FrontSeat.Accounts.Scope
  alias FrontSeat.Git
  alias FrontSeat.Projects
  alias FrontSeat.Runtime.LiveRuns
  alias FrontSeat.Tasks
  alias FrontSeat.Tasks.Task

  @claim_timeout :timer.seconds(5)

  @type op :: :check | :rebase

  @doc """
  Starts a background check of the task's branch against the remote.
  Tasks without a repository worktree have nothing to check; a job
  already running on the task is left alone.
  """
  @spec check_async(Task.t()) :: :ok
  def check_async(%Task{} = task) do
    if checkable?(task), do: _ = start(task, :check)
    :ok
  end

  @doc """
  The human-triggered check behind the row's *Check again* button.
  """
  @spec recheck(Scope.t() | nil, Task.t()) ::
          :ok | {:error, :unauthorized | :invalid_state | :already_running}
  def recheck(scope, %Task{} = task) do
    with :ok <- Policy.authorize(scope, :operate_task, task),
         :ok <- check_reviewable(task) do
      start(task, :check)
    end
  end

  @doc """
  Rebases the task's branch onto the remote ref it is behind, in the
  background. Refused while reviewers are still reading the worktree.
  """
  @spec rebase(Scope.t() | nil, Task.t()) ::
          :ok
          | {:error, :unauthorized | :invalid_state | :reviewers_running | :already_running}
  def rebase(scope, %Task{} = task) do
    with :ok <- Policy.authorize(scope, :operate_task, task),
         :ok <- check_reviewable(task),
         :ok <- check_no_reviewers(task.id) do
      start(task, :rebase)
    end
  end

  @doc """
  The job currently holding the task's sync slot, if any.
  """
  @spec running(pos_integer()) :: op() | nil
  def running(task_id) do
    case LiveRuns.lookup(task_id, :sync) do
      {_pid, %{op: op}} -> op
      nil -> nil
    end
  end

  ## Worker (inside FrontSeat.TaskSupervisor)

  # The caller waits for the worker's claim so `:already_running` is an
  # answer rather than a race — and so a rebase is visible in the
  # registry by the time this returns.
  defp start(%Task{} = task, op) do
    caller = self()
    ref = make_ref()

    {:ok, _pid} =
      Elixir.Task.Supervisor.start_child(FrontSeat.TaskSupervisor, fn ->
        claim = LiveRuns.register(task.id, :sync, %{op: op})
        send(caller, {ref, claim})
        if claim == :ok, do: run(task, op)
      end)

    receive do
      {^ref, claim} -> claim
    after
      @claim_timeout -> {:error, :already_running}
    end
  end

  defp run(%Task{id: task_id} = task, op) do
    broadcast(task_id, running_status(op))
    result = perform(task, op)

    _ = Tasks.put_branch_sync(task_id, result)
    # Before the announcement: whoever reloads on it must not find the
    # job still live.
    :ok = LiveRuns.unregister(task_id, :sync)
    broadcast(task_id, result.status)
  end

  defp perform(%Task{} = task, op) do
    job(op, sync_context(task))
  rescue
    exception ->
      detail = Git.redact(Exception.message(exception))
      Logger.warning("task #{task.id}: branch sync crashed — #{detail}")
      %{status: :check_failed, detail: detail}
  end

  defp job(:check, context) do
    with :ok <- refresh(context), do: compare(context)
  end

  defp job(:rebase, context) do
    with :ok <- refresh(context) do
      case compare(context) do
        %{status: :up_to_date} = result -> result
        behind -> rebase_onto(context, behind)
      end
    end
  end

  # A rebase a restart cut down would otherwise sit in the worktree
  # forever; nothing but this module starts one, so abandoning it is safe.
  defp refresh(%{path: path, token: token, forge: forge, task_id: task_id}) do
    if Git.rebase_in_progress?(path), do: _ = Git.abort_rebase(path)

    case Git.fetch(path, token: token) do
      {:ok, _output} ->
        :ok

      {:error, output} ->
        Logger.warning("task #{task_id}: branch sync could not fetch — #{Git.redact(output)}")

        %{
          status: :check_failed,
          detail: Git.remote_failure("check the remote", output, forge, not is_nil(token))
        }
    end
  end

  defp compare(%{path: path} = context) do
    {against, ref} = target(context)

    case Git.behind_count(path, ref) do
      {:ok, behind} when behind > 0 ->
        status = if Git.mergeable?(path, ref), do: :behind, else: :conflicts
        %{status: status, against: against, ref: ref, behind: behind}

      {:ok, 0} ->
        %{status: :up_to_date}

      :missing ->
        %{status: :up_to_date}

      {:error, output} ->
        %{status: :check_failed, detail: output |> Git.failure_reason() |> Git.redact()}
    end
  end

  defp target(%{path: path, branch: branch, base_branch: base_branch}) do
    case Git.behind_count(path, "origin/#{branch}") do
      :missing -> {:base_branch, "origin/#{base_branch}"}
      _exists -> {:task_branch, "origin/#{branch}"}
    end
  end

  defp rebase_onto(%{path: path, task_id: task_id} = context, %{ref: ref} = behind) do
    with :ok <- commit_remainder(path),
         {:ok, _output} <- Git.rebase(path, ref) do
      Tasks.record_step(task_id, :commit, :system, "branch sync", "rebased onto #{ref}")
      compare(context)
    else
      {:error, output} ->
        _ = Git.abort_rebase(path)
        Logger.warning("task #{task_id}: rebase onto #{ref} failed — #{Git.redact(output)}")
        Map.merge(behind, %{status: :conflicts, detail: conflict_detail(output)})
    end
  end

  # `:noop` when the agent already committed everything.
  defp commit_remainder(path) do
    case Git.commit_all(path, "FrontSeat: checkpoint before rebase") do
      {:error, output} -> {:error, output}
      _committed_or_noop -> :ok
    end
  end

  # Git names the file in a `CONFLICT` line, which says more than the
  # `error: could not apply` that follows it.
  defp conflict_detail(output) do
    output
    |> String.split("\n", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.find(Git.failure_reason(output), &String.starts_with?(&1, "CONFLICT"))
    |> Git.redact()
  end

  defp sync_context(%Task{} = task) do
    repository = Projects.get_repository!(task.repository_id)
    forge = Git.forge(repository.git_url)

    %{
      task_id: task.id,
      path: task.worktree_path,
      branch: task.branch_name,
      base_branch: repository.default_branch,
      forge: forge,
      token: forge_token(task.project_id, forge)
    }
  end

  defp forge_token(_project_id, :other), do: nil
  defp forge_token(project_id, {kind, _owner, _repo}), do: Projects.forge_token(project_id, kind)

  defp checkable?(%Task{target: :repo, repository_id: repository_id} = task)
       when not is_nil(repository_id) do
    is_binary(task.worktree_path) and is_binary(task.branch_name) and
      File.dir?(task.worktree_path)
  end

  defp checkable?(%Task{}), do: false

  defp check_reviewable(%Task{state: :review, run_state: :idle} = task) do
    if checkable?(task), do: :ok, else: {:error, :invalid_state}
  end

  defp check_reviewable(%Task{}), do: {:error, :invalid_state}

  defp check_no_reviewers(task_id) do
    reviewing? =
      task_id |> LiveRuns.list() |> Enum.any?(fn {_pid, meta} -> meta.kind == :review end)

    if reviewing?, do: {:error, :reviewers_running}, else: :ok
  end

  defp running_status(:check), do: :checking
  defp running_status(:rebase), do: :rebasing

  defp broadcast(task_id, status) do
    Phoenix.PubSub.broadcast(
      FrontSeat.PubSub,
      Tasks.task_topic(task_id),
      {:task_event, task_id, {:branch_sync, status}}
    )
  end
end
