defmodule FrontSeatWeb.Api.EvidenceControllerTest do
  use FrontSeatWeb.ConnCase, async: true

  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Evidence
  alias FrontSeat.Evidence.RunToken
  alias FrontSeat.LicenseHelpers
  alias FrontSeat.Tasks

  setup do
    project = project_fixture()

    container_task =
      executing_run(task_fixture(project.id, %{target: :repo, execution_env: :container}))

    local_task = task_fixture(project.id, %{target: :repo, execution_env: :local})
    %{container_task: container_task, local_task: local_task}
  end

  describe "POST /api/v1/runs/evidence" do
    test "stores evidence for the task named by the run token", %{
      conn: conn,
      container_task: task
    } do
      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "shot.png",
        content_type: "image/png"
      }

      conn =
        conn
        |> bearer(token_for(task))
        |> post(~p"/api/v1/runs/evidence", %{"file" => upload, "caption" => "it works"})

      assert %{"data" => %{"filename" => "shot.png"}} = json_response(conn, 201)
      assert [attachment] = Evidence.list_task_evidence(task.id)
      assert attachment.caption == "it works"
    end

    test "a missing file is a validation error", %{conn: conn, container_task: task} do
      conn = conn |> bearer(token_for(task)) |> post(~p"/api/v1/runs/evidence", %{})

      assert %{"error" => %{"code" => "validation_failed", "fields" => %{"file" => _}}} =
               json_response(conn, 422)
    end

    test "an unsupported extension is a validation error", %{
      conn: conn,
      container_task: task
    } do
      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "notes.txt",
        content_type: "text/plain"
      }

      conn =
        conn
        |> bearer(token_for(task))
        |> post(~p"/api/v1/runs/evidence", %{"file" => upload})

      assert %{"error" => %{"code" => "validation_failed", "fields" => %{"file" => _}}} =
               json_response(conn, 422)
    end

    test "a local-execution task's token is refused", %{conn: conn, local_task: task} do
      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "shot.png",
        content_type: "image/png"
      }

      conn =
        conn
        |> bearer(token_for(executing_run(task)))
        |> post(~p"/api/v1/runs/evidence", %{"file" => upload})

      assert_unauthorized(conn)
    end

    test "a missing token is a 401", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/runs/evidence", %{})
      assert_unauthorized(conn)
    end

    test "a human personal access token does not authenticate this pipeline", %{
      conn: conn,
      container_task: task
    } do
      user = FrontSeat.AccountsFixtures.user_fixture()
      {plaintext, _token} = FrontSeat.AccountsFixtures.api_token_fixture(user)

      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "shot.png",
        content_type: "image/png"
      }

      conn =
        conn
        |> bearer(plaintext)
        |> post(~p"/api/v1/runs/evidence", %{"file" => upload})

      assert_unauthorized(conn)
      assert Evidence.list_task_evidence(task.id) == []
    end

    test "refused once the license drops container_execution_env", %{
      conn: conn,
      container_task: task
    } do
      LicenseHelpers.grant_community!()
      on_exit(&LicenseHelpers.grant_owner!/0)

      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "shot.png",
        content_type: "image/png"
      }

      conn =
        conn
        |> bearer(token_for(task))
        |> post(~p"/api/v1/runs/evidence", %{"file" => upload})

      assert_unauthorized(conn)
    end

    test "a token is refused once its run has ended", %{conn: conn, container_task: task} do
      token = token_for(task)
      {:ok, _task} = Tasks.complete_run(task)

      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "shot.png",
        content_type: "image/png"
      }

      conn = conn |> bearer(token) |> post(~p"/api/v1/runs/evidence", %{"file" => upload})

      assert_unauthorized(conn)
    end

    test "a token from an earlier run is refused once a new run starts", %{
      conn: conn,
      container_task: task
    } do
      stale_token = token_for(task)
      task = executing_run(task)

      upload = %Plug.Upload{
        path: write_tmp!("bytes"),
        filename: "shot.png",
        content_type: "image/png"
      }

      conn =
        conn |> bearer(stale_token) |> post(~p"/api/v1/runs/evidence", %{"file" => upload})

      assert_unauthorized(conn)
      assert Evidence.list_task_evidence(task.id) == []
    end
  end

  # Simulates what TaskRunner's dispatch does: mint a fresh evidence
  # run_id (Evidence.start_run/1) and move the task into :executing.
  defp executing_run(task) do
    {:ok, task} = Evidence.start_run(task)
    put_context!(task, state: :running, run_state: :executing)
  end

  defp token_for(%{id: id, evidence_run_id: run_id}), do: RunToken.sign(id, run_id)

  defp write_tmp!(data) do
    path = Path.join(System.tmp_dir!(), "evidence-upload-#{System.unique_integer([:positive])}")
    File.write!(path, data)
    path
  end

  defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)

  defp assert_unauthorized(conn) do
    assert %{"error" => %{"code" => "unauthorized"}} = json_response(conn, 401)
  end
end
