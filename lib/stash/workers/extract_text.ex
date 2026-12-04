defmodule Stash.Workers.ExtractText do
  @moduledoc """
  Reads the text out of a saved PDF, image or Office file for search.
  """
  use Oban.Worker,
    queue: :extract,
    max_attempts: 1,
    unique: [keys: [:id], states: [:available, :scheduled, :executing]]

  alias Stash.{Extract, Items}
  alias Stash.Items.Item

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"id" => id}}) do
    with %Item{kind: "file"} = item <- Items.get_item(id) do
      if Extract.extractable?(item.mime_type) do
        case Extract.extract(item) do
          {:ok, text} -> Items.update_metadata(item, %{body: text, status: "ready", error: nil})
          {:error, reason} -> Items.update_metadata(item, %{status: "failed", error: reason})
        end
      else
        # Plain text is indexed when saved; nothing to do for other types
        Items.update_metadata(item, %{status: "ready", error: nil})
      end
    end

    :ok
  end
end
