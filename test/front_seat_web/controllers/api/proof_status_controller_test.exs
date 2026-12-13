defmodule FrontSeatWeb.Api.ProofStatusControllerTest do
  use FrontSeatWeb.ConnCase, async: true

  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Evidence
  alias FrontSeat.Evidence.RunToken
  alias FrontSeat.Tasks

  setup do
    project = project_fixture()
    task = task_fixture(project.id, %{target: :repo, execution_env: :container})
    {:ok, task} = Evidence.start_run(task)
    container_task = put_context!(task, state: :running, run_state: :executing)
    %{container_task: container_task}
  end

  describe "PUT /api/v1/runs/proof_status" do
    test "sets status and reason for the task named by the run token", %{
      conn: conn,
      container_task: task
    } do
      conn =
        conn
        |> bearer(token_for(task))
        |> put(~p"/api/v1/runs/proof_status", %{
          "status" => "provided",
          "reason" => "all criteria shown above"
        })

      assert %{"data" => %{"proof_status" => "provided", "proof_reason" => reason}} =
               json_response(conn, 200)

      assert reason == "all criteria shown above"
      assert Tasks.get_task!(task.id).proof_status == :provided
    end

    test "an invalid status is a validation error", %{conn: conn, container_task: task} do
      conn =
        conn
        |> bearer(token_for(task))
        |> put(~p"/api/v1/runs/proof_status", %{"status" => "bogus", "reason" => "x"})

      assert %{"error" => %{"code" => "validation_failed", "fields" => %{"status" => _}}} =
               json_response(conn, 422)
    end

    test "a missing reason is a validation error", %{conn: conn, container_task: task} do
      conn =
        conn
        |> bearer(token_for(task))
        |> put(~p"/api/v1/runs/proof_status", %{"status" => "provided"})

      assert %{"error" => %{"code" => "validation_failed", "fields" => %{"reason" => _}}} =
               json_response(conn, 422)
    end

    test "a missing token is a 401", %{conn: conn} do
      conn = put(conn, ~p"/api/v1/runs/proof_status", %{"status" => "provided", "reason" => "x"})
      assert %{"error" => %{"code" => "unauthorized"}} = json_response(conn, 401)
    end

    test "a token is refused once its run has ended", %{conn: conn, container_task: task} do
      token = token_for(task)
      {:ok, _task} = Tasks.complete_run(task)

      conn =
        conn
        |> bearer(token)
        |> put(~p"/api/v1/runs/proof_status", %{"status" => "provided", "reason" => "x"})

      assert %{"error" => %{"code" => "unauthorized"}} = json_response(conn, 401)
    end

    test "a token from an earlier run is refused once a new run starts", %{
      conn: conn,
      container_task: task
    } do
      stale_token = token_for(task)
      {:ok, task} = Evidence.start_run(task)
      _task = put_context!(task, state: :running, run_state: :executing)

      conn =
        conn
        |> bearer(stale_token)
        |> put(~p"/api/v1/runs/proof_status", %{"status" => "provided", "reason" => "x"})

      assert %{"error" => %{"code" => "unauthorized"}} = json_response(conn, 401)
    end
  end

  defp token_for(%{id: id, evidence_run_id: run_id}), do: RunToken.sign(id, run_id)

  defp bearer(conn, token), do: put_req_header(conn, "authorization", "Bearer " <> token)
end
