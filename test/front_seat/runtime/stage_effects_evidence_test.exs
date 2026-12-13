defmodule FrontSeat.Runtime.StageEffectsEvidenceTest do
  use FrontSeat.DataCase, async: true

  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Evidence
  alias FrontSeat.EvidenceStore
  alias FrontSeat.Runtime.StageEffects
  alias FrontSeat.Tasks

  # repository_id: nil hits the cheap `do_discard_context`/`do_release_context`
  # early-return clause (no git/docker work), isolating the evidence-clearing
  # wiring (ADR-0020) from the rest of context teardown, which is exercised
  # elsewhere (e.g. send_back_cleanup_test.exs).
  defp seeded_container_task do
    project = project_fixture()
    task = task_fixture(project.id, %{target: :repo, execution_env: :container})
    {:ok, attachment} = Evidence.add_evidence(task, "bytes", "shot.png")
    {:ok, task} = Evidence.set_proof_status(task, :provided, "shown above")
    %{task: task, attachment: attachment}
  end

  describe "discard_context/1" do
    test "clears evidence rows, bytes, and proof status" do
      %{task: task, attachment: attachment} = seeded_container_task()

      assert :ok = StageEffects.discard_context(task)

      assert Evidence.list_task_evidence(task.id) == []
      assert {:error, :enoent} = EvidenceStore.impl().get(attachment.storage_key)

      reloaded = Tasks.get_task!(task.id)
      assert reloaded.proof_status == :not_applicable
    end
  end

  describe "release_context/1" do
    test "clears evidence rows, bytes, and proof status" do
      %{task: task, attachment: attachment} = seeded_container_task()

      assert :ok = StageEffects.release_context(task)

      assert Evidence.list_task_evidence(task.id) == []
      assert {:error, :enoent} = EvidenceStore.impl().get(attachment.storage_key)

      reloaded = Tasks.get_task!(task.id)
      assert reloaded.proof_status == :not_applicable
    end
  end
end
