defmodule FrontSeat.BranchSyncTest do
  use FrontSeat.DataCase, async: false

  import FrontSeat.AccountsFixtures
  import FrontSeat.AgentsFixtures
  import FrontSeat.GitHelpers
  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Accounts.Scope
  alias FrontSeat.BranchSync
  alias FrontSeat.Executor.LocalSubprocess
  alias FrontSeat.Git
  alias FrontSeat.Runtime
  alias FrontSeat.Runtime.LiveRuns
  alias FrontSeat.Tasks

  # A Review task whose worktree holds one committed file, with the task
  # topic subscribed so the worker's announcements land in the mailbox.
  defp reviewed_repo_task do
    project = project_fixture()
    git_url = create_origin!()
    repository = repository_fixture(project.id, %{git_url: git_url, default_branch: "main"})
    executor = agent_fixture(%{roles: [:execute], work_type: :code})

    task =
      task_fixture(project.id, %{
        title: "Add pricing page",
        work_type: :code,
        target: :repo,
        repository_id: repository.id,
        agent_id: executor.id
      })

    {:ok, context} = LocalSubprocess.provision(task)
    File.write!(Path.join(context.path, "pricing.html"), "<h1>Pricing</h1>\n")
    {:ok, _} = Git.commit_all(context.path, "add pricing")

    {:ok, task} = task.id |> Tasks.get_task!() |> executing_task() |> Tasks.complete_run()
    Phoenix.PubSub.subscribe(FrontSeat.PubSub, Tasks.task_topic(task.id))

    %{task: task, context: context, git_url: git_url, project: project}
  end

  # The remote copy of the task branch, as a first approve would leave it.
  defp push_branch!(context) do
    {:ok, _} = Git.push(context.path, context.branch_name)
    :ok
  end

  defp await_sync(task, running, status) do
    task_id = task.id
    assert_receive {:task_event, ^task_id, {:branch_sync, ^running}}, 5_000
    assert_receive {:task_event, ^task_id, {:branch_sync, ^status}}, 5_000
    Tasks.get_task!(task_id).branch_sync
  end

  defp check!(task, status) do
    :ok = BranchSync.check_async(task)
    await_sync(task, :checking, status)
  end

  describe "check_async/1" do
    test "reports a branch the remote has not moved under as up to date" do
      %{task: task} = reviewed_repo_task()

      sync = check!(task, :up_to_date)

      assert sync.status == :up_to_date
      assert sync.checked_at
      assert BranchSync.running(task.id) == nil
    end

    test "finds new commits on the default branch of a never-pushed branch" do
      %{task: task, git_url: git_url} = reviewed_repo_task()
      commit_on_origin!(git_url, "CHANGELOG.md", "one\n")
      commit_on_origin!(git_url, "NOTES.md", "two\n")

      sync = check!(task, :behind)

      assert sync.against == :base_branch
      assert sync.ref == "origin/main"
      assert sync.behind == 2
    end

    test "prefers the branch's own remote copy once it was pushed" do
      %{task: task, context: context, git_url: git_url} = reviewed_repo_task()
      push_branch!(context)
      commit_on_origin!(git_url, "hotfix.md", "fixed by hand\n", context.branch_name)
      # Moving main too must not change the verdict: rebasing a published
      # branch onto it would only get the next push rejected.
      commit_on_origin!(git_url, "CHANGELOG.md", "one\n")

      sync = check!(task, :behind)

      assert sync.against == :task_branch
      assert sync.ref == "origin/#{context.branch_name}"
      assert sync.behind == 1
    end

    test "predicts a conflict without touching the worktree" do
      %{task: task, context: context, git_url: git_url} = reviewed_repo_task()
      commit_on_origin!(git_url, "pricing.html", "<h1>Other pricing</h1>\n")
      {:ok, head} = Git.head_sha(context.path)

      sync = check!(task, :conflicts)

      assert sync.against == :base_branch
      assert {:ok, ^head} = Git.head_sha(context.path)
      refute Git.rebase_in_progress?(context.path)
    end

    test "records a remote it cannot reach as a failed check" do
      %{task: task, context: context} = reviewed_repo_task()
      {:ok, _} = Git.git(context.path, ["remote", "set-url", "origin", "/nope.git"])

      ExUnit.CaptureLog.capture_log(fn ->
        sync = check!(task, :check_failed)
        assert sync.detail =~ "could not check the remote"
      end)
    end

    test "ignores a task with nothing to check" do
      project = project_fixture()
      task = task_fixture(project.id, %{work_type: :content, target: :folder})

      assert BranchSync.check_async(task) == :ok
      assert BranchSync.running(task.id) == nil
    end
  end

  describe "rebase/2" do
    test "replays the branch onto the moved default branch" do
      %{task: task, context: context, git_url: git_url} = reviewed_repo_task()
      commit_on_origin!(git_url, "CHANGELOG.md", "one\n")
      # A remainder the agent left uncommitted travels along.
      File.write!(Path.join(context.path, "faq.html"), "<h1>FAQ</h1>\n")

      assert :ok = BranchSync.rebase(admin_scope(), task)
      sync = await_sync(task, :rebasing, :up_to_date)

      assert sync.status == :up_to_date
      assert File.exists?(Path.join(context.path, "CHANGELOG.md"))
      assert File.exists?(Path.join(context.path, "faq.html"))
      assert {:ok, 0} = Git.behind_count(context.path, "origin/main")
      assert Enum.any?(Tasks.steps(task.id), &(&1.summary == "rebased onto origin/main"))
    end

    test "makes a rejected approve pushable again" do
      %{task: task, context: context, git_url: git_url} = reviewed_repo_task()
      push_branch!(context)
      commit_on_origin!(git_url, "hotfix.md", "fixed by hand\n", context.branch_name)
      assert {:error, _stale} = Git.push(context.path, context.branch_name)

      assert :ok = BranchSync.rebase(admin_scope(), task)
      await_sync(task, :rebasing, :up_to_date)

      assert {:ok, _pushed} = Git.push(context.path, context.branch_name)
    end

    test "aborts on a conflict and leaves the branch as it was" do
      %{task: task, context: context, git_url: git_url} = reviewed_repo_task()
      commit_on_origin!(git_url, "pricing.html", "<h1>Other pricing</h1>\n")
      {:ok, head} = Git.head_sha(context.path)

      ExUnit.CaptureLog.capture_log(fn ->
        assert :ok = BranchSync.rebase(admin_scope(), task)
        sync = await_sync(task, :rebasing, :conflicts)

        assert sync.ref == "origin/main"
        assert sync.detail =~ "pricing.html"
      end)

      assert {:ok, ^head} = Git.head_sha(context.path)
      refute Git.rebase_in_progress?(context.path)
      assert File.read!(Path.join(context.path, "pricing.html")) == "<h1>Pricing</h1>\n"
    end

    test "requires permission to operate the task" do
      %{task: task, project: project} = reviewed_repo_task()
      reporter = user_fixture()
      membership_fixture(project, reporter, :reporter)

      assert BranchSync.rebase(Scope.for_user(reporter), task) == {:error, :unauthorized}
      assert BranchSync.recheck(Scope.for_user(reporter), task) == {:error, :unauthorized}
    end

    test "is refused outside an idle Review" do
      %{task: task} = reviewed_repo_task()
      finalizing = put_context!(task, %{run_state: :finalizing})

      assert BranchSync.rebase(admin_scope(), finalizing) == {:error, :invalid_state}
    end

    test "is refused while a reviewer still reads the worktree" do
      %{task: task} = reviewed_repo_task()
      :ok = LiveRuns.register(task.id, {:review, 1})

      assert BranchSync.rebase(admin_scope(), task) == {:error, :reviewers_running}
    end

    test "holds one slot per task, and blocks the Review exits while it rebases" do
      %{task: task} = reviewed_repo_task()
      # Standing in for a rebase in flight.
      :ok = LiveRuns.register(task.id, :sync, %{op: :rebase})

      assert BranchSync.running(task.id) == :rebase
      assert BranchSync.rebase(admin_scope(), task) == {:error, :already_running}
      assert BranchSync.recheck(admin_scope(), task) == {:error, :already_running}

      scope = admin_scope()
      assert Runtime.approve(scope, task) == {:error, :branch_sync_running}
      assert Runtime.request_changes(scope, task, "again") == {:error, :branch_sync_running}
      assert Runtime.send_back_to_planning(scope, task) == {:error, :branch_sync_running}
      assert Tasks.get_task!(task.id).state == :review
    end
  end

  describe "entering Review" do
    setup do
      Application.put_env(:front_seat, :branch_sync_on_review, true)
      on_exit(fn -> Application.put_env(:front_seat, :branch_sync_on_review, false) end)
    end

    test "checks the branch as the run completes" do
      project = project_fixture()
      git_url = create_origin!()
      repository = repository_fixture(project.id, %{git_url: git_url, default_branch: "main"})
      executor = agent_fixture(%{roles: [:execute], work_type: :code})

      task =
        task_fixture(project.id, %{
          work_type: :code,
          target: :repo,
          repository_id: repository.id,
          agent_id: executor.id
        })

      {:ok, context} = LocalSubprocess.provision(task)
      File.write!(Path.join(context.path, "pricing.html"), "<h1>Pricing</h1>\n")
      {:ok, _} = Git.commit_all(context.path, "add pricing")
      commit_on_origin!(git_url, "CHANGELOG.md", "one\n")

      task = task.id |> Tasks.get_task!() |> executing_task()
      Phoenix.PubSub.subscribe(FrontSeat.PubSub, Tasks.task_topic(task.id))

      {:ok, task} = Runtime.complete_run(task)

      assert await_sync(task, :checking, :behind).behind == 1
    end
  end
end
