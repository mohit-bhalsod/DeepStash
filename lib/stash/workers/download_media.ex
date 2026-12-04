defmodule Stash.Workers.DownloadMedia do
  @moduledoc """
  Downloads a link's video/audio with yt-dlp and stores it in the vault,
  attached to the link item. Progress is broadcast while it runs.
  """
  use Oban.Worker,
    queue: :media,
    max_attempts: 1,
    unique: [keys: [:id], states: [:available, :scheduled, :executing]]

  alias Stash.{Items, Media}
  alias Stash.Items.Item

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => id}}) do
    with %Item{kind: "link"} = item <- Items.get_item(id) do
      {:ok, item} = Items.update_metadata(item, %{media_status: "downloading", media_error: nil})

      on_progress = fn pct ->
        # yt-dlp reports 0-100% for the video stream, then again for the audio.
        # Only ever move forward, so the bar doesn't jump back to zero.
        if pct > Process.get(:stash_last_pct, -1) do
          Process.put(:stash_last_pct, pct)
          Items.broadcast_progress(item.id, pct)
        end
      end

      case Media.download(item.url, on_progress) do
        {:ok, path, dir} ->
          result = Items.attach_media_file(item, path)
          File.rm_rf(dir)

          with {:error, reason} <- result do
            Items.update_metadata(item, %{media_status: "failed", media_error: reason})
          end

        {:error, reason} ->
          Items.update_metadata(item, %{media_status: "failed", media_error: reason})
      end
    end

    :ok
  end
end
