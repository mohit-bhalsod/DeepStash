defmodule Stash.Workers.FetchLink do
  @moduledoc """
  Fetches a link's page and stores its title, description and text, then
  queues a check for video/audio. Network errors are retried; HTTP 4xx is final.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [keys: [:id], states: [:available, :scheduled, :executing, :retryable]]

  alias Stash.{Items, Links}
  alias Stash.Items.Item

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => id}, attempt: attempt, max_attempts: max_attempts}) do
    with %Item{kind: "link"} = item <- Items.get_item(id) do
      case Links.fetch_metadata(item.url) do
        {:ok, meta} ->
          meta = keep_given_title(meta, item)

          {:ok, item} =
            Items.update_metadata(item, Map.merge(meta, %{status: "ready", error: nil}))

          maybe_probe(item, meta)

        {:error, reason} ->
          if attempt < max_attempts and not String.starts_with?(reason, "HTTP 4") do
            {:error, reason}
          else
            {:ok, item} = Items.update_metadata(item, %{status: "failed", error: reason})
            # Sites that refuse plain page fetches often still work with yt-dlp
            maybe_probe(item, %{})
          end
      end
    else
      _ -> :ok
    end
  end

  # A page without a title falls back to its URL; a title sent along with the
  # link (e.g. by the browser extension) is better than that.
  defp keep_given_title(%{title: url} = meta, %Item{url: url, title: given}) when given != url,
    do: Map.delete(meta, :title)

  defp keep_given_title(meta, _item), do: meta

  # Links straight to a PDF, ZIP… can't be video pages.
  defp maybe_probe(item, meta) do
    case Map.get(meta, :mime_type) do
      mime when mime in [nil, "text/html"] -> Items.check_media(item)
      "video/" <> _ -> Items.check_media(item)
      "audio/" <> _ -> Items.check_media(item)
      _ -> :ok
    end

    :ok
  end

  @impl Oban.Worker
  def backoff(%Oban.Job{attempt: attempt}), do: 30 * attempt * attempt
end
