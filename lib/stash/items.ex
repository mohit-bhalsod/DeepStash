defmodule Stash.Items do
  @moduledoc """
  Saving, finding and removing items.
  """
  import Ecto.Query

  require Logger

  alias Stash.{Extract, Repo, Vault}
  alias Stash.Items.Item
  alias Stash.Workers.{DownloadMedia, ExtractText, FetchLink, ProbeMedia}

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

  @doc "Tells open pages how far a media download has got."
  def broadcast_progress(id, pct) do
    Phoenix.PubSub.broadcast(Stash.PubSub, @topic, {:media_progress, id, pct})
  end

  ## Reading

  def get_item!(id), do: Repo.get!(Item, id)
  def get_item(id), do: Repo.get(Item, id)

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

  @doc """
  Saves a note. The first line with text becomes its title.

  Options: `:description`, the person's own description of the item;
  `:verbatim`, true to keep whitespace around the text.
  """
  def create_note(text, tags \\ [], opts \\ []) do
    trimmed = String.trim(text)

    %Item{}
    |> Item.changeset(%{
      kind: "note",
      body: if(opts[:verbatim], do: text, else: trimmed),
      title: note_title(text),
      tags: normalize_tags(tags),
      user_description: clean_description(opts[:description])
    })
    |> Repo.insert()
    |> broadcast(:item_saved)
  end

  defp note_title(text) do
    text |> String.trim() |> String.split("\n", parts: 2) |> hd() |> String.slice(0, 120)
  end

  @doc """
  Saves a link and fetches its title and description in the background.

  Options: `:title`, shown until the page's own title has been fetched (and
  kept when the page has none), e.g. the tab title sent by the extension;
  `:description`, the person's own description of the item.

  Returns `{:error, {:duplicate, item}}` when the URL is already saved.
  """
  def create_link(url, tags \\ [], opts \\ []) do
    url = normalize_url(url)
    title = opts |> Keyword.get(:title) |> clean_title()

    case Repo.get_by(Item, url: url) do
      %Item{} = existing ->
        {:error, {:duplicate, existing}}

      nil ->
        %Item{}
        |> Item.changeset(%{
          kind: "link",
          url: url,
          title: title || url,
          status: "pending",
          tags: normalize_tags(tags),
          user_description: clean_description(opts[:description])
        })
        |> Repo.insert()
        |> broadcast(:item_saved)
        |> tap(fn
          {:ok, item} -> enqueue(FetchLink, item)
          _ -> :ok
        end)
    end
  end

  @doc """
  Copies a file into the vault and saves it.

  Options: `:description`, the person's own description of the item.

  Returns `{:error, {:duplicate, item}}` when a file with the same contents is
  already saved.
  """
  def create_file(source, filename, mime_type \\ nil, tags \\ [], opts \\ []) do
    sha = Vault.sha256(source)

    case Repo.get_by(Item, sha256: sha) do
      %Item{} = existing ->
        {:error, {:duplicate, existing}}

      nil ->
        %{size: size} = File.stat!(source)
        mime = detect_mime(filename, mime_type)
        extract? = Extract.extractable?(mime)

        with {:ok, relative} <- Vault.store(source, filename, sha) do
          %Item{}
          |> Item.changeset(%{
            kind: "file",
            status: if(extract?, do: "pending", else: "ready"),
            title: filename,
            original_filename: filename,
            mime_type: mime,
            size: size,
            sha256: sha,
            file_path: relative,
            body: indexable_text(source, mime, size),
            tags: normalize_tags(tags),
            user_description: clean_description(opts[:description])
          })
          |> Repo.insert()
          |> tap(fn
            {:error, _} -> Vault.delete(relative)
            {:ok, item} -> if extract?, do: enqueue(ExtractText, item)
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

  @doc """
  Updates what the person wrote about an item: its `:description` and `:tags`,
  and for a note its text as `:body`, kept exactly as given. A note's title
  follows its text. Keys left out are kept as they are; an empty description
  removes it, but a note can't be emptied.
  """
  def update_details(%Item{} = item, attrs) when is_map(attrs) do
    changes =
      Enum.reduce(attrs, %{}, fn
        {key, tags}, acc when key in [:tags, "tags"] ->
          Map.put(acc, :tags, normalize_tags(tags))

        {key, text}, acc when key in [:description, "description"] ->
          Map.put(acc, :user_description, clean_description(text))

        {key, text}, acc
        when key in [:body, "body"] and item.kind == "note" and is_binary(text) ->
          # Browsers may submit textarea line breaks as CRLF
          text = String.replace(text, "\r\n", "\n")
          Map.merge(acc, %{body: text, title: note_title(text)})

        _other, acc ->
          acc
      end)

    item
    |> Item.changeset(changes)
    |> Repo.update()
    |> broadcast(:item_saved)
  end

  @doc "Stores what background work learned about an item."
  def update_metadata(%Item{} = item, attrs) do
    item
    |> Item.changeset(attrs)
    |> Repo.update()
    |> broadcast(:item_saved)
  end

  @doc "Runs an item's background work again: refetch a link, re-read a file."
  def retry(%Item{kind: "link"} = item) do
    with {:ok, item} <- update_metadata(item, %{status: "pending", error: nil}) do
      enqueue(FetchLink, item)
      {:ok, item}
    end
  end

  def retry(%Item{kind: "file"} = item) do
    with {:ok, item} <- update_metadata(item, %{status: "pending", error: nil}) do
      enqueue(ExtractText, item)
      {:ok, item}
    end
  end

  @doc "Queues a check for video/audio behind a link."
  def check_media(%Item{kind: "link"} = item), do: enqueue(ProbeMedia, item)

  @doc "Queues a download of a link's video/audio."
  def download_media(%Item{kind: "link", media_status: status} = item)
      when status in ["available", "failed"] do
    with {:ok, item} <- update_metadata(item, %{media_status: "queued", media_error: nil}) do
      enqueue(DownloadMedia, item)
      {:ok, item}
    end
  end

  def download_media(%Item{}), do: {:error, :not_downloadable}

  @doc """
  Stores a downloaded media file in the vault and attaches it to its link.
  """
  def attach_media_file(%Item{kind: "link"} = item, path) do
    sha = Vault.sha256(path)

    case Repo.get_by(Item, sha256: sha) do
      %Item{id: id} when id != item.id ->
        {:error, "this file is already saved as another item"}

      _ ->
        %{size: size} = File.stat!(path)
        filename = (item.media["title"] || item.title) <> Path.extname(path)

        with {:ok, relative} <- Vault.store(path, filename, sha) do
          old = item.file_path

          item
          |> Item.changeset(%{
            file_path: relative,
            original_filename: Vault.safe_name(filename),
            mime_type: MIME.from_path(path),
            size: size,
            sha256: sha,
            media_status: "downloaded",
            media_error: nil
          })
          |> Repo.update()
          |> tap(fn
            {:ok, _} -> if old && old != relative, do: Vault.delete(old)
            {:error, _} -> Vault.delete(relative)
          end)
          |> broadcast(:item_saved)
        end
    end
  end

  defp enqueue(worker, %Item{id: id}) do
    case %{id: id} |> worker.new() |> Oban.insert() do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.error("Could not queue #{inspect(worker)} for item #{id}: #{inspect(reason)}")
    end
  end

  @doc """
  Queues work for items that need it, e.g. after an upgrade adds a feature or
  after a restart interrupted something. Safe to run repeatedly: duplicate jobs
  are not created.
  """
  def backfill do
    # Links left waiting (milestone 1 fetched in plain tasks that didn't survive restarts)
    from(i in Item, where: i.kind == "link" and i.status == "pending")
    |> Repo.all()
    |> Enum.each(&enqueue(FetchLink, &1))

    # Links never checked for video. The SQLite adapter may store a nil map as
    # the JSON text 'null' rather than SQL NULL, so match both.
    from(i in Item,
      where:
        i.kind == "link" and i.status != "pending" and
          (is_nil(i.media) or fragment("? = 'null'", i.media))
    )
    |> Repo.all()
    |> Enum.each(&enqueue(ProbeMedia, &1))

    # Files whose text was never extracted
    from(i in Item, where: i.kind == "file" and is_nil(i.body) and i.status != "failed")
    |> Repo.all()
    |> Enum.filter(&Extract.extractable?(&1.mime_type))
    |> Enum.each(fn item ->
      {:ok, item} = update_metadata(item, %{status: "pending"})
      enqueue(ExtractText, item)
    end)

    # Downloads cut off by a restart
    from(i in Item, where: i.media_status == "downloading")
    |> Repo.update_all(set: [media_status: "failed", media_error: "Interrupted. Try again."])

    :ok
  end

  ## Deleting

  @doc "Deletes an item and its copy in the vault (files and downloaded media)."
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

  defp clean_title(title) when is_binary(title) do
    case title |> String.trim() |> String.slice(0, 500) do
      "" -> nil
      title -> title
    end
  end

  defp clean_title(_), do: nil

  defp clean_description(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  defp clean_description(_), do: nil

  @doc "Adds `https://` when the scheme is missing and trims whitespace."
  def normalize_url(url) do
    url = String.trim(url)
    if String.match?(url, ~r{^[a-z][a-z0-9+.-]*://}i), do: url, else: "https://" <> url
  end
end
