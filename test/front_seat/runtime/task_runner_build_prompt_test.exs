defmodule FrontSeat.Runtime.TaskRunnerBuildPromptTest do
  use FrontSeat.DataCase, async: true

  import FrontSeat.ImagesFixtures
  import FrontSeat.TasksFixtures

  alias FrontSeat.Runtime.TaskRunner

  describe "build_prompt/1" do
    test "omits the images section when nothing is attached" do
      %{task: task} = runnable_task_fixture()

      refute TaskRunner.build_prompt(task) =~ "Attached images"
    end

    test "lists each attached image by its staged relative path" do
      %{task: task} = runnable_task_fixture()
      image_fixture(task, %{filename: "screenshot.png"})
      image_fixture(task, %{filename: "mockup.jpg"})

      prompt = TaskRunner.build_prompt(task)

      assert prompt =~ "## Attached images"
      assert prompt =~ ".frontseat-task-data/screenshot.png"
      assert prompt =~ ".frontseat-task-data/mockup.jpg"
    end

    test "a rework prompt (next_prompt set) is the feedback verbatim, without the images section" do
      %{task: task} = runnable_task_fixture()
      image_fixture(task, %{filename: "screenshot.png"})
      task = put_context!(task, %{next_prompt: "please fix the header"})

      assert TaskRunner.build_prompt(task) == "please fix the header"
    end
  end
end
