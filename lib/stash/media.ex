defmodule Stash.Media do
  @moduledoc """
  Finds video/audio behind a link and downloads it, using yt-dlp.
  """
  require Logger

  alias Stash.Tools

  # Best video up to 1080p plus best audio, else the best single file.
  @default_format "bv*[height<=1080]+ba/b[height<=1080]/b"

  @doc """
  Asks yt-dlp whether `url` is a video or audio page it supports, without
  downloading anything. Returns `{:ok, info}` or `:none`.

  yt-dlp's "generic" extractor is turned off: it would fetch every page a
  second time just to look for embedded players.
  """
  def probe(url) do
    args = [
      "-J",
      "--no-playlist",
      "--skip-download",
      "--no-warnings",
      "--quiet",
      "--socket-timeout",
      "15",
      "--use-extractors",
      "default,-generic",
      url
    ]

    # Error output is captured too (not just logged to the console): with
    # --quiet and --no-warnings yt-dlp only prints there when it fails, and
    # then the output isn't parsed.
    with {:ok, output} <- Tools.run(:yt_dlp, args, timeout: 90_000, stderr_to_stdout: true),
         {:ok, json} <- Jason.decode(output),
         {:ok, info} <- summarize(json) do
      {:ok, info}
    else
      {:error, reason} ->
        Logger.debug("No media at #{url}: #{inspect(reason)}")
        :none

      :none ->
        :none
    end
  end

  @doc false
  def summarize(%{"_type" => type}) when type not in [nil, "video"], do: :none

  def summarize(json) when is_map(json) do
    formats = json["formats"] || []
    has_video? = Enum.any?([json | formats], &(&1["vcodec"] not in [nil, "none"]))
    has_audio? = Enum.any?([json | formats], &(&1["acodec"] not in [nil, "none"]))

    if has_video? or has_audio? do
      {:ok,
       %{
         "kind" => if(has_video?, do: "video", else: "audio"),
         "title" => json["title"],
         "description" => json["description"] && String.slice(json["description"], 0, 2000),
         "duration" => json["duration"],
         "uploader" => json["uploader"] || json["channel"],
         "thumbnail" => json["thumbnail"],
         "extractor" => json["extractor_key"],
         "filesize" => json["filesize_approx"] || json["filesize"]
       }
       |> Map.reject(fn {_key, value} -> is_nil(value) end)}
    else
      :none
    end
  end

  def summarize(_), do: :none

  @doc """
  Downloads the media at `url` into a new temporary directory.
  `on_progress` is called with the percentage (0-100) as it changes.

  Returns `{:ok, file_path, temp_dir}`; the caller removes `temp_dir`.
  """
  def download(url, on_progress) do
    dir = Path.join(System.tmp_dir!(), "stash-media-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    format =
      :stash |> Application.get_env(__MODULE__, []) |> Keyword.get(:format, @default_format)

    args = [
      "--no-playlist",
      "--no-warnings",
      "--newline",
      "--color",
      "never",
      "--quiet",
      "--progress",
      "--progress-template",
      "download:STASH-PROGRESS %(progress._percent_str)s",
      "--no-simulate",
      "--print",
      "after_move:STASH-FILE %(filepath)s",
      "-f",
      format,
      # Prefer H.264 video and AAC audio, which every browser and phone plays
      "-S",
      "vcodec:h264,res,acodec:m4a",
      "--merge-output-format",
      "mp4",
      "-o",
      Path.join(dir, "media.%(ext)s"),
      url
    ]

    on_line = fn line ->
      case Regex.run(~r/STASH-PROGRESS\s+([\d.]+)%/, line) do
        [_, pct] -> pct |> Float.parse() |> elem(0) |> trunc() |> on_progress.()
        nil -> :ok
      end
    end

    case Tools.stream(:yt_dlp, args, on_line) do
      {:ok, lines} ->
        case downloaded_file(lines, dir) do
          nil ->
            File.rm_rf(dir)
            {:error, "yt-dlp finished but no file was saved"}

          path ->
            {:ok, path, dir}
        end

      {:error, reason, lines} ->
        File.rm_rf(dir)
        {:error, error_message(reason, lines)}
    end
  end

  defp downloaded_file(lines, dir) do
    from_output =
      Enum.find_value(lines, fn
        "STASH-FILE " <> path -> if File.regular?(path), do: path
        _ -> nil
      end)

    from_output ||
      dir |> File.ls!() |> Enum.map(&Path.join(dir, &1)) |> Enum.find(&File.regular?/1)
  end

  # yt-dlp's own "ERROR: ..." line is more useful than the exit code.
  defp error_message(reason, lines) do
    Enum.find_value(lines, reason, fn
      "ERROR: " <> message -> String.slice(message, 0, 300)
      _ -> nil
    end)
  end
end
