defmodule StashWeb.Api.ItemController do
  @moduledoc """
  Saves items sent by the browser extension and the Windows scripts.

  `POST /api/items` with one of:

    * `{"url": "...", "title": "...", "tags": [...]}` - a link; `title` is
      shown until the page has been fetched
    * `{"text": "...", "tags": [...]}` - a link if the text is one, else a note;
      trailing `#tags` in the text become tags
    * multipart form with a `file` field (and optional `tags`) - a file

  Each may also carry a `description`, the person's own note about the item.
  `tags` may be a list or a comma separated string. Answers `201` with the
  new item, or `200` with `"duplicate": true` and the item already saved.
  """
  use StashWeb, :controller

  alias Stash.{Capture, Items}
  alias Stash.Items.Item

  def create(conn, %{"file" => %Plug.Upload{} = upload} = params) do
    upload.path
    |> Items.create_file(upload.filename, upload.content_type, tags(params), details(params))
    |> respond(conn)
  end

  def create(conn, %{"url" => url} = params) when is_binary(url) and url != "" do
    url
    |> Items.create_link(tags(params), [title: params["title"]] ++ details(params))
    |> respond(conn)
  end

  def create(conn, %{"text" => text} = params) when is_binary(text) do
    text
    |> Capture.save(tags(params), details(params))
    |> respond(conn)
  end

  def create(conn, _params) do
    conn
    |> put_status(:unprocessable_entity)
    |> json(%{error: ~s(Send "url", "text", or a "file" upload.)})
  end

  defp tags(%{"tags" => tags}) when is_binary(tags) or is_list(tags), do: tags
  defp tags(_), do: []

  defp details(%{"description" => text}) when is_binary(text), do: [description: text]
  defp details(_), do: []

  defp respond({:ok, item}, conn) do
    conn |> put_status(:created) |> json(%{item: item_json(item)})
  end

  defp respond({:error, {:duplicate, item}}, conn) do
    json(conn, %{item: item_json(item), duplicate: true})
  end

  defp respond({:error, :empty}, conn) do
    conn |> put_status(:unprocessable_entity) |> json(%{error: "Nothing to save."})
  end

  defp respond({:error, %Ecto.Changeset{} = changeset}, conn) do
    errors = Ecto.Changeset.traverse_errors(changeset, fn {msg, _opts} -> msg end)

    conn
    |> put_status(:unprocessable_entity)
    |> json(%{error: "Could not save.", details: errors})
  end

  defp respond({:error, reason}, conn) do
    conn
    |> put_status(:internal_server_error)
    |> json(%{error: "Could not save: #{inspect(reason)}"})
  end

  defp item_json(%Item{} = item) do
    %{
      id: item.id,
      kind: item.kind,
      title: item.title,
      url: item.url,
      description: item.user_description,
      tags: item.tags
    }
  end
end
