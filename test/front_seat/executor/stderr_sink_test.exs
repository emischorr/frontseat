defmodule FrontSeat.Executor.StderrSinkTest do
  use ExUnit.Case, async: true

  alias FrontSeat.Executor.StderrSink

  @moduletag :tmp_dir

  defp run(executable, args) do
    port = Port.open({:spawn_executable, executable}, [:binary, :exit_status, args: args])
    collect(port, "")
  end

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} -> collect(port, acc <> data)
      {^port, {:exit_status, status}} -> {acc, status}
    after
      5_000 -> flunk("process did not exit")
    end
  end

  test "leaves the command alone without a path" do
    assert StderrSink.wrap("/bin/echo", ["hi"], nil) == {"/bin/echo", ["hi"]}
  end

  test "appends stderr to the file and keeps stdout and the exit status", %{tmp_dir: tmp_dir} do
    path = Path.join([tmp_dir, "nested", "task.log"])
    sh = System.find_executable("sh")
    script = "echo out; echo first >&2; echo 'two words' >&2; exit 3"

    {executable, args} = StderrSink.wrap(sh, ["-c", script], path)

    assert run(executable, args) == {"out\n", 3}
    assert File.read!(path) == "first\ntwo words\n"
  end

  test "tail quotes only what was written after the offset", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "task.log")
    File.write!(path, "earlier run\n")
    offset = StderrSink.offset(path)
    File.write!(path, "this run\n", [:append])

    assert StderrSink.tail(path, offset) == "this run"
    assert StderrSink.tail(path, StderrSink.offset(path)) == ""
  end

  test "tail cuts overlong lines and keeps the last ones", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "task.log")
    lines = Enum.map(1..30, &"line #{&1}")
    File.write!(path, Enum.join([String.duplicate("x", 5_000) | lines], "\n"))

    tail = StderrSink.tail(path, 0)

    refute tail =~ "xxxx"
    assert tail =~ "line 30"
    refute tail =~ "line 10\n"
  end

  test "a missing file reads as empty", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "absent.log")

    assert StderrSink.offset(path) == 0
    assert StderrSink.tail(path, 0) == ""
  end

  test "an oversized file is started over at the next spawn", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "task.log")
    File.write!(path, String.duplicate("x", 1_100_000))

    {_executable, _args} = StderrSink.wrap("/bin/echo", [], path)

    refute File.exists?(path)
  end
end
