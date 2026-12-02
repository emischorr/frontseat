defmodule FrontSeatWeb.ImageControllerTest do
  use FrontSeatWeb.ConnCase, async: true

  import FrontSeat.ImagesFixtures
  import FrontSeat.ProjectsFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Images

  describe "unauthenticated" do
    test "redirects to the log-in page", %{conn: conn} do
      project = project_fixture()
      task = task_fixture(project.id, %{work_type: :content, target: :folder})
      image = image_fixture(task)

      conn = get(conn, ~p"/projects/#{project.id}/tasks/#{task.id}/images/#{image.id}")

      assert redirected_to(conn) == ~p"/users/log-in"
    end
  end

  describe "authenticated" do
    @moduletag role: :admin

    setup :register_and_log_in_user

    setup do
      %{project: project_fixture()}
    end

    test "streams the original file", %{conn: conn, project: project} do
      task = task_fixture(project.id, %{work_type: :content, target: :folder})
      image = image_fixture(task)

      conn = get(conn, ~p"/projects/#{project.id}/tasks/#{task.id}/images/#{image.id}")

      assert response_content_type(conn, :png) =~ "image/png"
      assert conn.resp_body != ""
    end

    test "404s for an image id not attached to that task", %{conn: conn, project: project} do
      task = task_fixture(project.id, %{work_type: :content, target: :folder})
      other_task = task_fixture(project.id, %{work_type: :content, target: :folder})
      image = image_fixture(other_task)

      assert_error_sent 404, fn ->
        get(conn, ~p"/projects/#{project.id}/tasks/#{task.id}/images/#{image.id}")
      end
    end

    test "404s for the thumbnail before processing has produced one", %{
      conn: conn,
      project: project
    } do
      task = task_fixture(project.id, %{work_type: :content, target: :folder})
      image = image_fixture(task)

      conn = get(conn, ~p"/projects/#{project.id}/tasks/#{task.id}/images/#{image.id}/thumbnail")

      assert conn.status == 404
    end

    test "streams the thumbnail once processed", %{conn: conn, project: project} do
      task = task_fixture(project.id, %{work_type: :content, target: :folder})
      image = image_fixture(task)
      {:ok, _image} = Images.mark_processed(image.id, 4, 4, 100, image.storage_key)

      conn = get(conn, ~p"/projects/#{project.id}/tasks/#{task.id}/images/#{image.id}/thumbnail")

      assert response_content_type(conn, :png) =~ "image/png"
    end
  end
end
