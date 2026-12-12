defmodule FrontSeat.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  You may define functions here to be used as helpers in
  your tests.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use FrontSeat.DataCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      alias FrontSeat.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import FrontSeat.DataCase
    end
  end

  setup tags do
    FrontSeat.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    test_pid = self()
    shared? = not tags[:async]
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(FrontSeat.Repo, shared: shared?)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    # Registered after stop_owner: on_exit callbacks run in reverse order,
    # so this settles while the owner (and its connection) is still alive.
    on_exit(fn -> settle_background_tasks(test_pid, shared?) end)
  end

  @settle_timeout 2_000

  @doc """
  Waits (bounded) for the test's fire-and-forget `FrontSeat.TaskSupervisor`
  children — e.g. a refinement or the post-run `kick_queue` — to finish before
  the sandbox owner stops, so they don't die mid-query with an
  "owner exited" error. A shared-mode test owns every child (sync tests run
  alone); an async test owns those whose `$callers` include it. Anything
  still running at the deadline is terminated.
  """
  @spec settle_background_tasks(pid(), boolean()) :: :ok
  def settle_background_tasks(test_pid, shared?) do
    deadline = System.monotonic_time(:millisecond) + @settle_timeout

    FrontSeat.TaskSupervisor
    |> Task.Supervisor.children()
    |> Enum.filter(&(shared? or started_by?(&1, test_pid)))
    |> Enum.map(&{&1, Process.monitor(&1)})
    |> Enum.each(fn {pid, ref} -> await_or_terminate(pid, ref, deadline) end)
  end

  defp started_by?(pid, test_pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, dict} -> test_pid in Keyword.get(dict, :"$callers", [])
      nil -> false
    end
  end

  defp await_or_terminate(pid, ref, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:DOWN, ^ref, :process, ^pid, _reason} -> :ok
    after
      remaining ->
        Task.Supervisor.terminate_child(FrontSeat.TaskSupervisor, pid)
        Process.demonitor(ref, [:flush])
        :ok
    end
  end

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(scope, %{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
