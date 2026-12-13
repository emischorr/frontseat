defmodule FrontSeat.Evidence.CleanupWorkerTest do
  use FrontSeat.DataCase, async: false
  use Oban.Testing, repo: FrontSeat.Repo

  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Evidence
  alias FrontSeat.Evidence.Attachment
  alias FrontSeat.Evidence.CleanupWorker
  alias FrontSeat.EvidenceStore
  alias FrontSeat.Repo

  setup do
    original = Application.get_env(:front_seat, :evidence_orphan_ttl_hours)
    Application.put_env(:front_seat, :evidence_orphan_ttl_hours, 6)
    on_exit(fn -> Application.put_env(:front_seat, :evidence_orphan_ttl_hours, original) end)
    :ok
  end

  defp container_task(state) do
    project = project_fixture()
    task = task_fixture(project.id, %{target: :repo, execution_env: :container})

    task
    |> Ecto.Changeset.change(state: state)
    |> Repo.update!()
  end

  defp seed_attachment!(task, inserted_at) do
    key = "#{task.project_id}/#{task.id}/orphan-#{System.unique_integer([:positive])}.png"
    :ok = EvidenceStore.impl().put(key, "bytes", "image/png")

    Repo.insert!(%Attachment{
      task_id: task.id,
      storage_key: key,
      filename: "shot.png",
      content_type: "image/png",
      byte_size: 5,
      inserted_at: DateTime.truncate(inserted_at, :second)
    })

    key
  end

  test "clears past-TTL evidence on a task that has reached a terminal state" do
    task = container_task(:done)
    key = seed_attachment!(task, DateTime.add(DateTime.utc_now(), -7 * 3600, :second))

    assert :ok = perform_job(CleanupWorker, %{})

    assert Evidence.list_task_evidence(task.id) == []
    assert {:error, :enoent} = EvidenceStore.impl().get(key)
  end

  test "leaves running/review evidence alone regardless of age" do
    for state <- [:running, :review] do
      task = container_task(state)
      key = seed_attachment!(task, DateTime.add(DateTime.utc_now(), -30 * 3600, :second))

      assert :ok = perform_job(CleanupWorker, %{})

      assert [_kept] = Evidence.list_task_evidence(task.id)
      assert {:ok, "bytes"} = EvidenceStore.impl().get(key)
    end
  end

  test "leaves a within-TTL orphan alone" do
    task = container_task(:planning)
    key = seed_attachment!(task, DateTime.add(DateTime.utc_now(), -1 * 3600, :second))

    assert :ok = perform_job(CleanupWorker, %{})

    assert [_kept] = Evidence.list_task_evidence(task.id)
    assert {:ok, "bytes"} = EvidenceStore.impl().get(key)
  end
end
