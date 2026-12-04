defmodule Stash.Tools do
  @moduledoc """
  Runs the external programs Stash relies on (yt-dlp, pdftotext, tesseract).

  Paths come from `config :stash, Stash.Tools, paths: [...]`, so tests can
  point them at stand-in scripts.
  """

  @names %{yt_dlp: "yt-dlp", pdftotext: "pdftotext", tesseract: "tesseract"}

  @doc "Full path of a tool, or nil when it isn't installed."
  def executable(tool) do
    configured =
      :stash
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:paths, [])
      |> Keyword.get(tool)

    command = configured || Map.fetch!(@names, tool)

    cond do
      Path.type(command) == :absolute and File.regular?(command) -> command
      Path.type(command) == :absolute -> nil
      true -> System.find_executable(command)
    end
  end

  @doc "Human-readable name of a tool."
  def name(tool), do: Map.fetch!(@names, tool)

  @doc """
  Runs a tool and returns its standard output.

  Options:
    * `:timeout` - milliseconds before the program is killed (default 2 minutes)
    * `:stderr_to_stdout` - include error output in the result (default false)
  """
  def run(tool, args, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 120_000)

    case executable(tool) do
      nil ->
        {:error, "#{name(tool)} is not installed"}

      exe ->
        # `timeout` (coreutils) kills the program itself, not just our wait for it.
        seconds = max(div(timeout, 1000), 1)

        {output, status} =
          System.cmd("timeout", ["--kill-after=5", "#{seconds}", exe | args],
            stderr_to_stdout: Keyword.get(opts, :stderr_to_stdout, false)
          )

        case status do
          0 -> {:ok, output}
          124 -> {:error, "#{name(tool)} took longer than #{seconds}s"}
          137 -> {:error, "#{name(tool)} took longer than #{seconds}s"}
          code -> {:error, "#{name(tool)} failed (exit #{code}): #{last_line(output)}"}
        end
    end
  end

  @doc """
  Runs a tool and calls `on_line` for each line it prints, as it prints it.
  Returns `{:ok, lines}` or `{:error, reason, lines}` (most recent lines first).
  """
  def stream(tool, args, on_line, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, :timer.hours(2))

    case executable(tool) do
      nil ->
        {:error, "#{name(tool)} is not installed", []}

      exe ->
        port =
          Port.open({:spawn_executable, exe}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            {:line, 8192},
            args: args
          ])

        deadline = System.monotonic_time(:millisecond) + timeout
        collect(port, tool, on_line, deadline, [], "")
    end
  end

  # Keeps the last lines only, for error messages.
  @keep_lines 50

  defp collect(port, tool, on_line, deadline, lines, partial) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {^port, {:data, {:noeol, chunk}}} ->
        collect(port, tool, on_line, deadline, lines, partial <> chunk)

      {^port, {:data, {:eol, chunk}}} ->
        line = partial <> chunk
        on_line.(line)
        collect(port, tool, on_line, deadline, Enum.take([line | lines], @keep_lines), "")

      {^port, {:exit_status, 0}} ->
        {:ok, lines}

      {^port, {:exit_status, code}} ->
        {:error, "#{name(tool)} failed (exit #{code}): #{List.first(lines, "")}", lines}
    after
      remaining ->
        kill(port)
        {:error, "#{name(tool)} took too long", lines}
    end
  end

  defp kill(port) do
    case Port.info(port, :os_pid) do
      {:os_pid, pid} -> System.cmd("kill", ["-9", "#{pid}"], stderr_to_stdout: true)
      _ -> :ok
    end

    Port.close(port)
  catch
    _, _ -> :ok
  end

  defp last_line(output) do
    output |> String.split("\n", trim: true) |> List.last("") |> String.slice(0, 300)
  end
end
