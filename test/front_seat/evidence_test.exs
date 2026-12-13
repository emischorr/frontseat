defmodule FrontSeat.EvidenceTest do
  use FrontSeat.DataCase, async: true

  import Bitwise, only: [|||: 2]
  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Evidence
  alias FrontSeat.EvidenceStore
  alias FrontSeat.LicenseHelpers
  alias FrontSeat.Tasks

  # Minimal hand-built EBML \\ Segment \\ Info \\ {TimecodeScale, Duration} —
  # see FrontSeat.Evidence.WebmDurationTest for the element-by-element
  # construction this mirrors.
  defp webm_bytes(duration_seconds) do
    header = element(<<0x1A, 0x45, 0xDF, 0xA3>>, <<0>>)
    timecode_scale = element(<<0x2A, 0xD7, 0xB1>>, <<1_000_000::24>>)
    duration = element(<<0x44, 0x89>>, <<duration_seconds * 1000::float-64>>)
    info = element(<<0x15, 0x49, 0xA9, 0x66>>, IO.iodata_to_binary([timecode_scale, duration]))
    segment = element(<<0x18, 0x53, 0x80, 0x67>>, info)
    header <> segment
  end

  defp element(id, body), do: id <> size_vint(byte_size(body)) <> body
  defp size_vint(value) when value < 0x80, do: <<0x80 ||| value>>

  defp container_task(attrs \\ %{}) do
    project = project_fixture()
    task_fixture(project.id, Enum.into(attrs, %{target: :repo, execution_env: :container}))
  end

  defp local_task(attrs \\ %{}) do
    project = project_fixture()
    task_fixture(project.id, Enum.into(attrs, %{target: :repo, execution_env: :local}))
  end

  describe "capturable?/2" do
    test "true only for a container-executed repo task under an entitled license" do
      assert Evidence.capturable?(:repo, :container)
      refute Evidence.capturable?(:repo, :local)
      refute Evidence.capturable?(:folder, :container)
      refute Evidence.capturable?(:folder, :local)
    end

    test "false once the license drops container_execution_env" do
      LicenseHelpers.grant_community!()
      on_exit(&LicenseHelpers.grant_owner!/0)

      refute Evidence.capturable?(:repo, :container)
    end
  end

  describe "add_evidence/4" do
    test "stores the file and inserts the row" do
      task = container_task()

      assert {:ok, attachment} =
               Evidence.add_evidence(task, "bytes", "screenshot.png", caption: "it works")

      assert attachment.task_id == task.id
      assert attachment.filename == "screenshot.png"
      assert attachment.content_type == "image/png"
      assert attachment.byte_size == byte_size("bytes")
      assert attachment.caption == "it works"
      assert attachment.criterion == nil
      assert {:ok, "bytes"} = EvidenceStore.impl().get(attachment.storage_key)
    end

    test "two captures of the same filename in one run do not collide" do
      task = container_task()

      {:ok, first} = Evidence.add_evidence(task, "one", "shot.png")
      {:ok, second} = Evidence.add_evidence(task, "two", "shot.png")

      assert first.storage_key != second.storage_key
      assert {:ok, "one"} = EvidenceStore.impl().get(first.storage_key)
      assert {:ok, "two"} = EvidenceStore.impl().get(second.storage_key)
    end

    test "strips directory components from the filename" do
      task = container_task()

      assert {:ok, attachment} =
               Evidence.add_evidence(task, "bytes", "../../etc/passwd.png")

      assert attachment.filename == "passwd.png"
    end

    test "rejects a task that is not capturable" do
      task = local_task()

      assert {:error, :not_capturable} = Evidence.add_evidence(task, "bytes", "shot.png")
    end

    test "rejects an unsupported extension" do
      task = container_task()

      assert {:error, :unsupported_content_type} =
               Evidence.add_evidence(task, "bytes", "notes.txt")
    end

    test "rejects a file over the configured size cap" do
      task = container_task()
      original = Application.get_env(:front_seat, :evidence_max_bytes)
      Application.put_env(:front_seat, :evidence_max_bytes, 4)
      on_exit(fn -> Application.put_env(:front_seat, :evidence_max_bytes, original) end)

      assert {:error, :too_large} = Evidence.add_evidence(task, "too many bytes", "shot.png")
    end

    test "accepts a webm at or under the duration cap" do
      task = container_task()

      assert {:ok, _attachment} = Evidence.add_evidence(task, webm_bytes(60), "clip.webm")
    end

    test "rejects a webm over the duration cap" do
      task = container_task()

      assert {:error, :too_long} = Evidence.add_evidence(task, webm_bytes(61), "clip.webm")
    end

    test "rejects a webm whose duration cannot be determined" do
      task = container_task()

      assert {:error, :duration_unknown} =
               Evidence.add_evidence(task, "not actually ebml", "clip.webm")
    end
  end

  describe "set_proof_status/3" do
    test "persists status and reason" do
      task = container_task()

      assert {:ok, updated} = Evidence.set_proof_status(task, :provided, "all criteria shown")

      assert updated.proof_status == :provided
      assert updated.proof_reason == "all criteria shown"
    end

    test "rejects a task that is not capturable" do
      task = local_task()

      assert {:error, :not_capturable} = Evidence.set_proof_status(task, :provided, "x")
    end

    test "rejects an invalid status" do
      task = container_task()

      assert {:error, :invalid_status} = Evidence.set_proof_status(task, :done, "x")
    end

    test "rejects a blank reason" do
      task = container_task()

      assert {:error, :reason_required} = Evidence.set_proof_status(task, :provided, "")
      assert {:error, :reason_required} = Evidence.set_proof_status(task, :provided, "   ")
    end

    test "rejects a multi-line reason" do
      task = container_task()

      assert {:error, :reason_must_be_one_line} =
               Evidence.set_proof_status(task, :provided, "line one\nline two")
    end

    test "rejects a reason over the length cap" do
      task = container_task()
      reason = String.duplicate("a", 281)

      assert {:error, :reason_too_long} = Evidence.set_proof_status(task, :provided, reason)
    end
  end

  describe "clear_task_evidence/1" do
    test "removes rows and bytes, and resets status with the capturable reason" do
      task = container_task()
      {:ok, a} = Evidence.add_evidence(task, "bytes", "one.png")
      {:ok, b} = Evidence.add_evidence(task, "bytes", "two.png")
      {:ok, task} = Evidence.set_proof_status(task, :provided, "shown above")

      assert :ok = Evidence.clear_task_evidence(task)

      assert Evidence.list_task_evidence(task.id) == []
      assert {:error, :enoent} = EvidenceStore.impl().get(a.storage_key)
      assert {:error, :enoent} = EvidenceStore.impl().get(b.storage_key)

      reloaded = Tasks.get_task!(task.id)
      assert reloaded.proof_status == :not_applicable
      assert reloaded.proof_reason == "no evidence reported for this run"
    end

    test "resets status with the ineligible reason for a non-capturable task" do
      task = local_task()

      assert :ok = Evidence.clear_task_evidence(task)

      reloaded = Tasks.get_task!(task.id)
      assert reloaded.proof_status == :not_applicable
      assert reloaded.proof_reason =~ "does not run in a container"
    end

    test "is a safe no-op when there is nothing to clear" do
      task = container_task()

      assert :ok = Evidence.clear_task_evidence(task)
      assert Evidence.list_task_evidence(task.id) == []
    end

    test "nulls out the evidence run id, invalidating any outstanding token" do
      task = container_task()
      {:ok, task} = Evidence.start_run(task)
      refute task.evidence_run_id == nil

      assert :ok = Evidence.clear_task_evidence(task)

      assert Tasks.get_task!(task.id).evidence_run_id == nil
    end
  end

  describe "start_run/1" do
    test "clears leftover evidence from a prior run and mints a fresh run id" do
      task = container_task()
      {:ok, old_attachment} = Evidence.add_evidence(task, "bytes", "stale.png")

      assert {:ok, updated} = Evidence.start_run(task)

      assert is_binary(updated.evidence_run_id)
      assert Evidence.list_task_evidence(task.id) == []
      assert {:error, :enoent} = EvidenceStore.impl().get(old_attachment.storage_key)
    end

    test "mints a different run id on every call" do
      task = container_task()

      {:ok, first} = Evidence.start_run(task)
      {:ok, second} = Evidence.start_run(first)

      refute first.evidence_run_id == second.evidence_run_id
    end
  end
end
