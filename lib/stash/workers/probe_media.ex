defmodule Stash.Workers.ProbeMedia do
  @moduledoc """
  Asks yt-dlp whether a link is a video/audio page. When it is, the item
  offers a Download button.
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
      case Media.probe(item.url) do
        {:ok, info} ->
          attrs = %{media: info}

          # Keep a finished or running download's state
          attrs =
            if item.media_status in [nil, "available", "failed"],
              do: Map.put(attrs, :media_status, "available"),
              else: attrs

          # Video sites often serve plain page fetches a generic or unrelated
          # description; yt-dlp's is the video's own.
          attrs =
            if info["description"] not in [nil, ""],
              do: Map.put(attrs, :description, info["description"]),
              else: attrs

          # Pages that couldn't be fetched still get a real title
          attrs =
            if item.title in [nil, item.url] and info["title"],
              do: Map.put(attrs, :title, info["title"]),
              else: attrs

          Items.update_metadata(item, attrs)

        :none ->
          # An empty map records "checked, nothing found"
          Items.update_metadata(item, %{media: %{}})
      end
    end

    :ok
  end
end
