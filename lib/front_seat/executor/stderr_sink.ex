defmodule FrontSeat.Executor.StderrSink do
  @moduledoc """
  Keeps a spawned process's stderr out of the instance log.

  A port opened without `:stderr_to_stdout` inherits the BEAM's stderr,
  so whatever a harness prints lands in the operator's log unframed and
  unattributed. `wrap/3` routes it into a file instead by launching the
  process through `sh -c 'exec "$@" 2>>file'` — `exec` replaces the
  shell, so the port still talks to the process itself and closing the
  port still reaches it. stdout is untouched.
  """

  # A file past this size is started over at the next spawn rather than
  # rotated: the output is diagnostic, and only the latest run's matters.
  @max_bytes 1_048_576
  @tail_lines 20
  @tail_line_bytes 300

  @script ~s(exec "$@" 2>>"$0")

  @doc """
  Rewrites a spawn so its stderr is appended to `path`. Returns the
  command unchanged without a path, or when the file cannot be prepared.
  """
  @spec wrap(String.t(), [String.t()], String.t() | nil) :: {String.t(), [String.t()]}
  def wrap(executable, args, nil), do: {executable, args}

  def wrap(executable, args, path) do
    with shell when is_binary(shell) <- System.find_executable("sh"),
         :ok <- prepare(path) do
      {shell, ["-c", @script, path, executable | args]}
    else
      _unavailable -> {executable, args}
    end
  end

  @doc """
  The current end of the file — the point a run's own output starts at.
  """
  @spec offset(String.t()) :: non_neg_integer()
  def offset(path) do
    case File.stat(path) do
      {:ok, %File.Stat{size: size}} -> size
      {:error, _reason} -> 0
    end
  end

  @doc """
  The last lines written after `offset`, each cut to a readable length —
  a runtime's error printer may quote minified source thousands of
  characters wide.
  """
  @spec tail(String.t(), non_neg_integer()) :: String.t()
  def tail(path, offset) do
    case File.read(path) do
      {:ok, content} when byte_size(content) > offset ->
        content
        |> binary_part(offset, byte_size(content) - offset)
        |> String.split("\n", trim: true)
        |> Enum.take(-@tail_lines)
        |> Enum.map_join("\n", &cut_line/1)

      _empty_or_missing ->
        ""
    end
  end

  defp prepare(path) do
    if offset(path) > @max_bytes, do: File.rm(path)
    File.mkdir_p(Path.dirname(path))
  end

  defp cut_line(line) do
    line = String.trim_trailing(line)

    if byte_size(line) > @tail_line_bytes do
      String.slice(line, 0, @tail_line_bytes) <> "…"
    else
      line
    end
  end
end
