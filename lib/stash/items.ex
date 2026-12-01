defmodule Stash.Items do
  @moduledoc """
  Saving, finding and removing items.
  """
  import Ecto.Query

  alias Stash.{Links, Repo, Vault}
  alias Stash.Items.Item

  @topic "items"
  # Largest text file whose contents are copied into the search index.
  @max_indexed_text 1_000_000

  ## Change notifications

  def subscribe, do: Phoenix.PubSub.subscribe(Stash.PubSub, @topic)

  defp broadcast({:ok, item} = result, event) do
    Phoenix.PubSub.broadcast(Stash.PubSub, @topic, {event, item})
    result
  end

  defp broadcast(result, _event), do: result

  ## Reading

  def get_item!(id), do: Repo.get!(Item, id)

  @doc """
  Lists items, newest first, or by relevance when searching.

  Options: `:q` (search text), `:kind`, `:tag`, `:limit` (default 200).
  """
  def list_items(opts \\ []) do
    limit = Keyword.get(opts, :limit, 200)

    query =
      Item
      |> filter_kind(opts[:kind])
      |> filter_tag(opts[:tag])

    case fts_query(opts[:q]) do
      nil ->
        query
        |> order_by([i], desc: i.inserted_at, desc: i.id)
        |> limit(^limit)
        |> Repo.all()

      fts ->
        search(query, fts, limit)
    end
  end

  defp filter_kind(query, kind) when kind in ["link", "file", "note"],
    do: where(query, [i], i.kind == ^kind)

  defp filter_kind(query, _), do: query

  defp filter_tag(query, tag) when is_binary(tag) and tag != "" do
    where(
      query,
      [i],
      fragment("EXISTS (SELECT 1 FROM json_each(?) WHERE value = ?)", i.tags, ^tag)
    )
  end

  defp filter_tag(query, _), do: query

  # Most relevant matches searched before kind/tag filters are applied.
  @max_matches 2000

  # Two steps, because the SQLite adapter can't join on a raw FTS query:
  # 1. ask the FTS index for matching ids, best first, with a highlighted excerpt
  # 2. load those items through the normal (filtered) query and keep FTS order
  defp search(query, fts, limit) do
    %{rows: rows} =
      Repo.query!(
        """
        SELECT rowid, snippet(items_fts, -1, char(1), char(2), '…', 16)
        FROM items_fts
        WHERE items_fts MATCH ?1
        ORDER BY rank
        LIMIT ?2
        """,
        [fts, @max_matches]
      )

    ranked =
      rows |> Enum.with_index() |> Map.new(fn {[id, snippet], pos} -> {id, {pos, snippet}} end)

    ids = Map.keys(ranked)

    query
    |> where([i], i.id in ^ids)
    |> Repo.all()
    |> Enum.sort_by(fn item -> ranked |> Map.fetch!(item.id) |> elem(0) end)
    |> Enum.take(limit)
    |> Enum.map(fn item -> %{item | snippet: ranked |> Map.fetch!(item.id) |> elem(1)} end)
  end

  @doc """
  Turns free text into a safe FTS5 query: every word must match, and the last
  part of each word may be unfinished (`"elix"` finds "elixir").
  """
  def fts_query(nil), do: nil

  def fts_query(text) when is_binary(text) do
    text
    |> String.split(~r/\s+/u, trim: true)
    |> Enum.map(&String.replace(&1, "\"", ""))
    |> Enum.filter(&String.match?(&1, ~r/[\p{L}\p{N}]/u))
    |> case do
      [] -> nil
      words -> Enum.map_join(words, " ", &~s("#{&1}"*))
    end
  end

  @doc "Number of items of each kind, e.g. `%{\"link\" => 3}`."
  def count_by_kind do
    from(i in Item, group_by: i.kind, select: {i.kind, count(i.id)})
    |> Repo.all()
    |> Map.new()
  end

  @doc "All tags in use with how many items have each, most used first."
  def list_tags do
    %{rows: rows} =
      Repo.query!("""
      SELECT t.value, count(*) AS n
      FROM items, json_each(items.tags) AS t
      GROUP BY t.value
      ORDER BY n DESC, t.value
      """)

    Enum.map(rows, fn [tag, n] -> {tag, n} end)
  end

  ## Saving

  @doc "Saves a note. The first line becomes its title."
  def create_note(text, tags \\ []) do
    text = String.trim(text)
    title = text |> String.split("\n", parts: 2) |> hd() |> String.slice(0, 120)

    %Item{}
    |> Item.changeset(%{kind: "note", body: text, title: title, tags: normalize_tags(tags)})
    |> Repo.insert()
    |> broadcast(:item_saved)
  end

  @doc """
  Saves a link and fetches its title and description in the background.

  Returns `{:error, {:duplicate, item}}` when the URL is already saved.
  """
  def create_link(url, tags \\ []) do
    url = normalize_url(url)

    case Repo.get_by(Item, url: url) do
      %Item{} = existing ->
        {:error, {:duplicate, existing}}

      nil ->
        %Item{}
        |> Item.changeset(%{
          kind: "link",
          url: url,
          title: url,
          status: "pending",
          tags: normalize_tags(tags)
        })
        |> Repo.insert()
        |> broadcast(:item_saved)
        |> tap(fn
          {:ok, item} -> Links.enrich_later(item)
          _ -> :ok
        end)
    end
  end

  @doc """
  Copies a file into the vault and saves it.

  Returns `{:error, {:duplicate, item}}` when a file with the same contents is
  already saved.
  """
  def create_file(source, filename, mime_type \\ nil, tags \\ []) do
    sha = Vault.sha256(source)

    case Repo.get_by(Item, sha256: sha) do
      %Item{} = existing ->
        {:error, {:duplicate, existing}}

      nil ->
        %{size: size} = File.stat!(source)
        mime = detect_mime(filename, mime_type)

        with {:ok, relative} <- Vault.store(source, filename, sha) do
          %Item{}
          |> Item.changeset(%{
            kind: "file",
            title: filename,
            original_filename: filename,
            mime_type: mime,
            size: size,
            sha256: sha,
            file_path: relative,
            body: indexable_text(source, mime, size),
            tags: normalize_tags(tags)
          })
          |> Repo.insert()
          |> tap(fn
            {:error, _} -> Vault.delete(relative)
            _ -> :ok
          end)
          |> broadcast(:item_saved)
        end
    end
  end

  defp detect_mime(filename, type) when type in [nil, "", "application/octet-stream"],
    do: MIME.from_path(filename)

  defp detect_mime(_filename, type), do: type

  defp indexable_text(path, "text/" <> _, size) when size <= @max_indexed_text do
    case File.read(path) do
      {:ok, text} -> if String.valid?(text), do: text
      _ -> nil
    end
  end

  defp indexable_text(_path, _mime, _size), do: nil

  ## Updating

  @doc "Replaces an item's tags. Accepts a list or a comma separated string."
  def update_tags(%Item{} = item, tags) do
    item
    |> Item.changeset(%{tags: normalize_tags(tags)})
    |> Repo.update()
    |> broadcast(:item_saved)
  end

  @doc "Stores metadata fetched for a link."
  def update_metadata(%Item{} = item, attrs) do
    item
    |> Item.changeset(attrs)
    |> Repo.update()
    |> broadcast(:item_saved)
  end

  @doc "Fetches a link's metadata again."
  def refresh_link(%Item{kind: "link"} = item) do
    with {:ok, item} <- update_metadata(item, %{status: "pending", error: nil}) do
      Links.enrich_later(item)
      {:ok, item}
    end
  end

  ## Deleting

  @doc "Deletes an item and, for files, its copy in the vault."
  def delete_item(%Item{} = item) do
    with {:ok, item} <- Repo.delete(item) do
      Vault.delete(item.file_path)
      broadcast({:ok, item}, :item_deleted)
    end
  end

  ## Helpers

  @doc """
  Lowercases tags, joins words with dashes and removes duplicates.
  `"Read later, #Elixir"` becomes `["read-later", "elixir"]`.
  """
  def normalize_tags(tags) when is_binary(tags), do: tags |> String.split(",") |> normalize_tags()

  def normalize_tags(tags) when is_list(tags) do
    tags
    |> Enum.map(fn tag ->
      tag
      |> String.trim()
      |> String.trim_leading("#")
      |> String.downcase()
      |> String.replace(~r/\s+/u, "-")
    end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  def normalize_tags(_), do: []

  @doc "Adds `https://` when the scheme is missing and trims whitespace."
  def normalize_url(url) do
    url = String.trim(url)
    if String.match?(url, ~r{^[a-z][a-z0-9+.-]*://}i), do: url, else: "https://" <> url
  end
end
