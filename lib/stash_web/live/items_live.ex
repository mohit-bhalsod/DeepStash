defmodule StashWeb.ItemsLive do
  @moduledoc """
  The main page: save links, notes and files, then search and filter them.
  """
  use StashWeb, :live_view

  alias Stash.Items
  alias Stash.Items.Item

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Items.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "Stash")
     |> assign(:capture_form, capture_form())
     |> assign(:upload_form, to_form(%{}, as: :upload))
     |> assign(:editing_id, nil)
     |> assign(:tags_form, nil)
     |> assign(:progress, %{})
     |> allow_upload(:files,
       accept: :any,
       max_entries: 20,
       max_file_size: 2_000_000_000,
       auto_upload: true,
       progress: &handle_progress/3
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{q: blank(params["q"]), kind: blank(params["kind"]), tag: blank(params["tag"])}

    {:noreply,
     socket
     |> assign(:filters, filters)
     |> assign(:search_form, to_form(%{"q" => filters.q || ""}, as: :search))
     |> load_items()}
  end

  defp load_items(socket) do
    %{q: q, kind: kind, tag: tag} = socket.assigns.filters
    items = Items.list_items(q: q, kind: kind, tag: tag)

    socket
    |> assign(:result_count, length(items))
    |> assign(:counts, Items.count_by_kind())
    |> assign(:tags, Items.list_tags())
    |> stream(:items, items, reset: true)
  end

  defp capture_form, do: to_form(%{"text" => ""}, as: :capture)

  ## Saving

  @impl true
  def handle_event("capture", %{"capture" => %{"text" => text}}, socket) do
    {content, tags} = parse_capture(text)

    result =
      cond do
        content == "" -> {:error, :empty}
        url?(content) -> Items.create_link(content, tags)
        true -> Items.create_note(content, tags)
      end

    case result do
      {:ok, _item} ->
        {:noreply,
         socket
         |> assign(:capture_form, capture_form())
         |> push_event("clear-input", %{id: "capture-input"})
         |> load_items()}

      {:error, :empty} ->
        {:noreply, socket}

      {:error, {:duplicate, item}} ->
        {:noreply, put_flash(socket, :info, "Already saved: #{item.title}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, "Could not save: #{changeset_error(changeset)}")}
    end
  end

  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :files, ref)}

  ## Searching and filtering

  def handle_event("search", %{"search" => %{"q" => q}}, socket) do
    {:noreply, push_patch(socket, to: filter_path(socket.assigns.filters, q: q), replace: true)}
  end

  ## Editing

  def handle_event("edit_tags", %{"id" => id}, socket) do
    item = Items.get_item!(id)
    form = to_form(%{"id" => item.id, "tags" => Enum.join(item.tags, ", ")}, as: :tags)
    {:noreply, socket |> assign(editing_id: item.id, tags_form: form) |> load_items()}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, socket |> assign(editing_id: nil, tags_form: nil) |> load_items()}
  end

  def handle_event("save_tags", %{"tags" => %{"id" => id, "tags" => tags}}, socket) do
    {:ok, _} = id |> Items.get_item!() |> Items.update_tags(tags)
    {:noreply, socket |> assign(editing_id: nil, tags_form: nil) |> load_items()}
  end

  def handle_event("retry", %{"id" => id}, socket) do
    {:ok, _} = id |> Items.get_item!() |> Items.retry()
    {:noreply, load_items(socket)}
  end

  def handle_event("download_media", %{"id" => id}, socket) do
    case id |> Items.get_item!() |> Items.download_media() do
      {:ok, _item} -> {:noreply, load_items(socket)}
      {:error, _} -> {:noreply, put_flash(socket, :error, "That download is already running.")}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    {:ok, _} = id |> Items.get_item!() |> Items.delete_item()
    {:noreply, load_items(socket)}
  end

  ## Uploads and live updates

  defp handle_progress(:files, entry, socket) do
    if entry.done? do
      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok, Items.create_file(path, entry.client_name, entry.client_type)}
        end)

      socket =
        case result do
          {:ok, _item} ->
            socket

          {:error, {:duplicate, item}} ->
            put_flash(socket, :info, "Already saved: #{item.title}")

          {:error, %Ecto.Changeset{} = changeset} ->
            put_flash(
              socket,
              :error,
              "Could not save #{entry.client_name}: #{changeset_error(changeset)}"
            )

          {:error, reason} ->
            put_flash(socket, :error, "Could not save #{entry.client_name}: #{inspect(reason)}")
        end

      {:noreply, load_items(socket)}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_info({event, %Item{}}, socket) when event in [:item_saved, :item_deleted] do
    {:noreply, load_items(socket)}
  end

  # Re-insert only the downloading item so its progress bar moves.
  def handle_info({:media_progress, id, pct}, socket) do
    socket = update(socket, :progress, &Map.put(&1, id, pct))

    case Items.get_item(id) do
      %Item{} = item -> {:noreply, stream_insert(socket, :items, item)}
      nil -> {:noreply, socket}
    end
  end

  ## Page

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div
        id="stash"
        phx-drop-target={@uploads.files.ref}
        class="space-y-8 rounded-box transition-shadow [&.phx-drop-target-active]:ring-2 [&.phx-drop-target-active]:ring-primary [&.phx-drop-target-active]:ring-offset-8 [&.phx-drop-target-active]:ring-offset-base-100"
      >
        <section id="capture" class="space-y-3">
          <.form
            for={@capture_form}
            id="capture-form"
            phx-submit="capture"
            class="flex items-start gap-2 [&_.fieldset]:mb-0"
          >
            <div class="flex-1">
              <.input
                field={@capture_form[:text]}
                id="capture-input"
                placeholder="Paste a link or type a note. Add #tags at the end."
                autocomplete="off"
                autofocus
                class="w-full rounded-field border border-base-300 bg-base-100 px-4 py-3 text-base shadow-sm outline-none transition placeholder:text-base-content/40 focus:border-primary focus:ring-4 focus:ring-primary/15"
              />
            </div>
            <button
              type="submit"
              id="capture-submit"
              class="rounded-field bg-primary px-5 py-3 font-medium text-primary-content shadow-sm transition hover:brightness-110 active:scale-[0.98] phx-submit-loading:opacity-60"
            >
              Save
            </button>
          </.form>

          <.form
            for={@upload_form}
            id="upload-form"
            phx-change="validate_upload"
            phx-submit="validate_upload"
            class="flex flex-wrap items-center gap-3 text-sm text-base-content/60"
          >
            <label
              for={@uploads.files.ref}
              class="inline-flex cursor-pointer items-center gap-1.5 rounded-field border border-base-300 px-3 py-1.5 font-medium text-base-content/80 transition hover:border-base-content/30 hover:bg-base-200"
            >
              <.icon name="hero-arrow-up-tray" class="size-4" /> Add files
            </label>
            <.live_file_input upload={@uploads.files} class="sr-only" />
            <span>or drop them anywhere on this page</span>
          </.form>

          <ul :if={@uploads.files.entries != []} id="upload-entries" class="space-y-2">
            <li
              :for={entry <- @uploads.files.entries}
              id={"upload-#{entry.ref}"}
              class="rounded-box border border-base-300 px-3 py-2 text-sm"
            >
              <div class="flex items-center justify-between gap-3">
                <span class="truncate">{entry.client_name}</span>
                <button
                  type="button"
                  phx-click="cancel_upload"
                  phx-value-ref={entry.ref}
                  aria-label="Cancel upload"
                  class="text-base-content/50 hover:text-base-content"
                >
                  <.icon name="hero-x-mark" class="size-4" />
                </button>
              </div>
              <div class="mt-1.5 h-1 overflow-hidden rounded-full bg-base-200">
                <div class="h-full bg-primary transition-[width]" style={"width: #{entry.progress}%"} />
              </div>
              <p :for={err <- upload_errors(@uploads.files, entry)} class="mt-1 text-error">
                {upload_error_text(err)}
              </p>
            </li>
          </ul>
          <p :for={err <- upload_errors(@uploads.files)} class="text-sm text-error">
            {upload_error_text(err)}
          </p>
        </section>

        <section id="filters" class="space-y-3">
          <.form
            for={@search_form}
            id="search-form"
            phx-change="search"
            phx-submit="search"
            class="relative [&_.fieldset]:mb-0"
          >
            <.icon
              name="hero-magnifying-glass"
              class="pointer-events-none absolute left-3 top-1/2 z-10 size-5 -translate-y-1/2 text-base-content/40"
            />
            <.input
              field={@search_form[:q]}
              id="search-input"
              type="search"
              placeholder="Search titles, pages, notes and file text"
              autocomplete="off"
              phx-debounce="250"
              class="w-full rounded-field border border-base-300 bg-base-200/60 py-2.5 pl-10 pr-4 outline-none transition placeholder:text-base-content/40 focus:border-primary focus:bg-base-100 focus:ring-4 focus:ring-primary/15"
            />
          </.form>

          <nav id="kind-filters" class="flex flex-wrap items-center gap-1.5 text-sm">
            <.chip
              :for={
                {label, kind} <- [
                  {"All", nil},
                  {"Links", "link"},
                  {"Files", "file"},
                  {"Notes", "note"}
                ]
              }
              id={"kind-#{kind || "all"}"}
              patch={filter_path(@filters, kind: kind)}
              active={@filters.kind == kind}
            >
              {label}
              <span class="tabular-nums opacity-60">{kind_count(@counts, kind)}</span>
            </.chip>
          </nav>

          <nav :if={@tags != []} id="tag-filters" class="flex flex-wrap items-center gap-1.5 text-sm">
            <.chip
              :for={{tag, n} <- @tags}
              id={"tag-#{tag}"}
              patch={filter_path(@filters, tag: if(@filters.tag == tag, do: nil, else: tag))}
              active={@filters.tag == tag}
            >
              #{tag} <span class="tabular-nums opacity-60">{n}</span>
            </.chip>
          </nav>

          <p :if={@filters.q} id="result-count" class="text-sm text-base-content/60">
            {@result_count} {if @result_count == 1, do: "result", else: "results"}
          </p>
        </section>

        <div id="items" phx-update="stream" class="divide-y divide-base-300">
          <div id="items-empty" class="hidden py-16 text-center text-base-content/50 only:block">
            <.icon name="hero-inbox" class="mx-auto mb-2 size-8" />
            <p>Nothing here yet.</p>
          </div>
          <.item_card
            :for={{dom_id, item} <- @streams.items}
            id={dom_id}
            item={item}
            filters={@filters}
            tags_form={if(@editing_id == item.id, do: @tags_form)}
            progress={@progress[item.id]}
          />
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :patch, :string, required: true
  attr :active, :boolean, default: false
  slot :inner_block, required: true

  defp chip(assigns) do
    ~H"""
    <.link
      id={@id}
      patch={@patch}
      class={[
        "inline-flex items-center gap-1.5 rounded-full border px-3 py-1 transition",
        if(@active,
          do: "border-primary bg-primary/10 text-base-content",
          else:
            "border-base-300 text-base-content/70 hover:border-base-content/30 hover:text-base-content"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :id, :string, required: true
  attr :item, Item, required: true
  attr :filters, :map, required: true
  attr :tags_form, :any, default: nil
  attr :progress, :integer, default: nil

  defp item_card(assigns) do
    ~H"""
    <article id={@id} class="group flex gap-4 py-4">
      <div class="grid size-10 shrink-0 place-items-center overflow-hidden rounded-lg bg-base-200 text-base-content/60">
        <img
          :if={thumbnail_src(@item)}
          src={thumbnail_src(@item)}
          alt=""
          loading="lazy"
          referrerpolicy="no-referrer"
          class="size-10 object-cover"
        />
        <.icon :if={!thumbnail_src(@item)} name={icon_for(@item)} class="size-5" />
      </div>

      <div class="min-w-0 flex-1 space-y-1">
        <div class="flex items-start justify-between gap-3">
          <h2 class="min-w-0 font-medium leading-snug">
            <a
              :if={href(@item)}
              href={href(@item)}
              target="_blank"
              rel="noopener noreferrer"
              class="line-clamp-2 break-words hover:underline"
            >
              {@item.title}
            </a>
            <span :if={!href(@item)} class="line-clamp-2 break-words">{@item.title}</span>
          </h2>

          <div class="flex shrink-0 items-center gap-1 transition sm:opacity-0 sm:group-hover:opacity-100 sm:group-focus-within:opacity-100">
            <button
              :if={@item.status == "failed"}
              type="button"
              id={"retry-#{@item.id}"}
              phx-click="retry"
              phx-value-id={@item.id}
              title={if(@item.kind == "link", do: "Fetch again", else: "Read text again")}
              class="rounded p-1.5 text-base-content/50 hover:bg-base-200 hover:text-base-content"
            >
              <.icon name="hero-arrow-path" class="size-4" />
            </button>
            <button
              type="button"
              id={"edit-tags-#{@item.id}"}
              phx-click="edit_tags"
              phx-value-id={@item.id}
              title="Edit tags"
              class="rounded p-1.5 text-base-content/50 hover:bg-base-200 hover:text-base-content"
            >
              <.icon name="hero-tag" class="size-4" />
            </button>
            <button
              type="button"
              id={"delete-#{@item.id}"}
              phx-click="delete"
              phx-value-id={@item.id}
              data-confirm="Delete this item? Saved files are removed from the vault too."
              title="Delete"
              class="rounded p-1.5 text-base-content/50 hover:bg-error/10 hover:text-error"
            >
              <.icon name="hero-trash" class="size-4" />
            </button>
          </div>
        </div>

        <p class="flex flex-wrap items-center gap-x-2 text-xs text-base-content/55">
          <span>{source(@item)}</span>
          <span aria-hidden="true">·</span>
          <time
            datetime={DateTime.to_iso8601(@item.inserted_at)}
            title={DateTime.to_string(@item.inserted_at)}
          >
            {relative_time(@item.inserted_at)}
          </time>
          <span :if={@item.status == "pending"} class="inline-flex items-center gap-1 text-info">
            <.icon name="hero-arrow-path" class="size-3 motion-safe:animate-spin" />
            {if(@item.kind == "link", do: "Fetching details", else: "Reading text")}
          </span>
          <span
            :if={@item.status == "failed"}
            id={"error-#{@item.id}"}
            class="text-error"
            title={@item.error}
          >
            {if(@item.kind == "link", do: "Couldn't fetch details", else: "Couldn't read text")}: {@item.error}
          </span>
        </p>

        <.media_row :if={@item.media_status} item={@item} progress={@progress} />

        <p :if={@item.snippet} class="line-clamp-3 text-sm text-base-content/75">
          <%= for {kind, text} <- highlight(@item.snippet) do %>
            <mark
              :if={kind == :mark}
              class="rounded-sm bg-warning/30 px-0.5 text-base-content"
            >{text}</mark><span :if={kind == :text}>{text}</span>
          <% end %>
        </p>
        <p
          :if={!@item.snippet && preview(@item)}
          class="line-clamp-3 whitespace-pre-line text-sm text-base-content/75"
        >
          {preview(@item)}
        </p>

        <.form
          :if={@tags_form}
          for={@tags_form}
          id={"tags-form-#{@item.id}"}
          phx-submit="save_tags"
          class="flex items-center gap-2 pt-1 [&_.fieldset]:mb-0"
        >
          <.input field={@tags_form[:id]} type="hidden" />
          <div class="flex-1">
            <.input
              field={@tags_form[:tags]}
              id={"tags-input-#{@item.id}"}
              placeholder="comma, separated, tags"
              autocomplete="off"
              phx-mounted={JS.focus()}
              class="w-full rounded-field border border-base-300 bg-base-100 px-3 py-1.5 text-sm outline-none focus:border-primary focus:ring-4 focus:ring-primary/15"
            />
          </div>
          <button
            type="submit"
            class="rounded-field bg-primary px-3 py-1.5 text-sm font-medium text-primary-content"
          >
            Save
          </button>
          <button
            type="button"
            phx-click="cancel_edit"
            class="px-2 py-1.5 text-sm text-base-content/60 hover:text-base-content"
          >
            Cancel
          </button>
        </.form>

        <div :if={!@tags_form && @item.tags != []} class="flex flex-wrap gap-1.5 pt-1">
          <.link
            :for={tag <- @item.tags}
            patch={filter_path(@filters, tag: tag)}
            class="rounded-full bg-base-200 px-2 py-0.5 text-xs text-base-content/70 transition hover:bg-base-300 hover:text-base-content"
          >
            #{tag}
          </.link>
        </div>
      </div>
    </article>
    """
  end

  attr :item, Item, required: true
  attr :progress, :integer, default: nil

  # Download controls for links that have video/audio behind them.
  defp media_row(assigns) do
    ~H"""
    <div id={"media-#{@item.id}"} class="flex flex-wrap items-center gap-2 pt-1 text-sm">
      <%= case @item.media_status do %>
        <% status when status in ["available", "failed"] -> %>
          <button
            type="button"
            id={"download-#{@item.id}"}
            phx-click="download_media"
            phx-value-id={@item.id}
            class="inline-flex items-center gap-1.5 rounded-field border border-base-300 px-2.5 py-1 font-medium text-base-content/80 transition hover:border-primary hover:text-base-content active:scale-[0.98]"
          >
            <.icon name="hero-arrow-down-tray" class="size-4" />
            {if(status == "failed", do: "Try download again", else: "Download #{media_kind(@item)}")}
          </button>
          <span :if={@item.media["filesize"]} class="text-xs text-base-content/55">
            about {format_size(@item.media["filesize"])}
          </span>
          <span :if={status == "failed"} class="text-xs text-error" title={@item.media_error}>
            {@item.media_error}
          </span>
        <% "queued" -> %>
          <span class="inline-flex items-center gap-1.5 text-xs text-base-content/60">
            <.icon name="hero-clock" class="size-4" /> Waiting to download
          </span>
        <% "downloading" -> %>
          <div
            class="flex min-w-48 flex-1 items-center gap-2"
            role="progressbar"
            aria-valuenow={@progress || 0}
          >
            <div class="h-1.5 flex-1 overflow-hidden rounded-full bg-base-200">
              <div
                class="h-full bg-primary transition-[width] duration-300"
                style={"width: #{@progress || 0}%"}
              />
            </div>
            <span class="min-w-10 text-right text-xs tabular-nums text-base-content/60">
              {if(@progress == 100, do: "Finishing", else: "#{@progress || 0}%")}
            </span>
          </div>
        <% "downloaded" -> %>
          <a
            id={"play-#{@item.id}"}
            href={~p"/items/#{@item.id}/file"}
            target="_blank"
            class="inline-flex items-center gap-1.5 rounded-field bg-primary/10 px-2.5 py-1 font-medium text-base-content transition hover:bg-primary/20"
          >
            <.icon name="hero-play" class="size-4" /> Play saved {media_kind(@item)}
          </a>
          <span class="text-xs text-base-content/55">{format_size(@item.size)} in your vault</span>
      <% end %>
    </div>
    """
  end

  ## Helpers

  @doc false
  # Splits trailing `#tags` off what was typed: "https://x.com #read #later"
  # becomes {"https://x.com", ["#read", "#later"]}.
  def parse_capture(text) do
    text = String.trim(text)

    case Regex.run(~r/^(.*?)((?:(?:^|\s+)#[\p{L}\p{N}_\-\/]+)+)$/su, text) do
      [_, content, tag_part] ->
        {String.trim(content), String.split(tag_part, ~r/\s+/u, trim: true)}

      nil ->
        {text, []}
    end
  end

  # Endings that make "name.ext" a filename rather than a domain.
  @file_extensions ~w(txt md pdf doc docx xls xlsx ppt pptx csv json xml html htm js ts ex exs
                      py rb go rs c h cpp java png jpg jpeg gif webp svg mp3 mp4 mov mkv zip tar gz
                      log yml yaml toml ini sh exe dll)

  @doc false
  # A link is "http(s)://…", "www.…", or one word shaped like a domain
  # ("news.ycombinator.com", "example.com/path").
  def url?(text) do
    cond do
      String.match?(text, ~r{^(https?://|www\.)\S+$}i) ->
        true

      match = Regex.run(~r"^(?:[a-z0-9-]+\.)+([a-z]{2,24})(?::\d+)?(?:[/?#]\S*)?$"i, text) ->
        [_, tld] = match
        String.downcase(tld) not in @file_extensions

      true ->
        false
    end
  end

  defp filter_path(filters, overrides) do
    params =
      filters
      |> Map.merge(Map.new(overrides))
      |> Enum.reject(fn {_key, value} -> value in [nil, ""] end)

    if params == [], do: ~p"/", else: ~p"/?#{params}"
  end

  defp blank(nil), do: nil

  defp blank(value) do
    case String.trim(value) do
      "" -> nil
      value -> value
    end
  end

  defp kind_count(counts, nil), do: counts |> Map.values() |> Enum.sum()
  defp kind_count(counts, kind), do: Map.get(counts, kind, 0)

  defp href(%Item{kind: "link", url: url}), do: url
  defp href(%Item{kind: "file", id: id}), do: ~p"/items/#{id}/file"
  defp href(_), do: nil

  defp thumbnail_src(%Item{kind: "file", mime_type: "image/svg+xml"}), do: nil

  defp thumbnail_src(%Item{kind: "file", mime_type: "image/" <> _, id: id}),
    do: ~p"/items/#{id}/file"

  defp thumbnail_src(%Item{kind: "link", media: %{"thumbnail" => "https://" <> _ = url}}),
    do: url

  defp thumbnail_src(_), do: nil

  defp icon_for(%Item{kind: "link", media: %{"kind" => "video"}}), do: "hero-film"
  defp icon_for(%Item{kind: "link", media: %{"kind" => "audio"}}), do: "hero-musical-note"
  defp icon_for(%Item{kind: "link"}), do: "hero-link"
  defp icon_for(%Item{kind: "note"}), do: "hero-pencil-square"
  defp icon_for(%Item{mime_type: "image/" <> _}), do: "hero-photo"
  defp icon_for(%Item{mime_type: "video/" <> _}), do: "hero-film"
  defp icon_for(%Item{mime_type: "audio/" <> _}), do: "hero-musical-note"
  defp icon_for(%Item{mime_type: "application/pdf"}), do: "hero-document-text"

  defp icon_for(%Item{mime_type: mime})
       when mime in [
              "application/zip",
              "application/x-tar",
              "application/gzip",
              "application/x-7z-compressed"
            ],
       do: "hero-archive-box"

  defp icon_for(_), do: "hero-document"

  defp source(%Item{kind: "link", url: url, site_name: site, media: media}) do
    host =
      url |> URI.parse() |> Map.get(:host, "") |> to_string() |> String.replace_prefix("www.", "")

    place =
      if site && !String.contains?(String.downcase(site), host),
        do: "#{site} · #{host}",
        else: host

    media = media || %{}

    [place, media["uploader"], format_duration(media["duration"])]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end

  defp source(%Item{kind: "file"} = item), do: "#{file_type(item)} · #{format_size(item.size)}"
  defp source(%Item{kind: "note"}), do: "Note"

  defp file_type(%Item{original_filename: name, mime_type: mime}) do
    case Path.extname(name || "") do
      "." <> ext when ext != "" -> String.upcase(ext)
      _ -> mime || "File"
    end
  end

  defp preview(%Item{kind: "link", description: description}), do: description

  defp preview(%Item{kind: "note", body: body}) do
    case String.split(body || "", "\n", parts: 2) do
      [_title, rest] -> blank(rest)
      _ -> nil
    end
  end

  defp preview(_), do: nil

  # The search snippet marks matches with \x01 ... \x02.
  defp highlight(snippet) do
    [first | rest] = String.split(snippet, "\x01")

    parts =
      Enum.flat_map(rest, fn part ->
        case String.split(part, "\x02", parts: 2) do
          [match, after_match] -> [{:mark, match}, {:text, after_match}]
          [match] -> [{:mark, match}]
        end
      end)

    Enum.reject([{:text, first} | parts], fn {_, text} -> text == "" end)
  end

  defp media_kind(%Item{media: %{"kind" => "audio"}}), do: "audio"
  defp media_kind(_), do: "video"

  defp format_duration(seconds) when is_number(seconds) and seconds > 0 do
    total = round(seconds)
    {h, m, s} = {div(total, 3600), div(rem(total, 3600), 60), rem(total, 60)}
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    if h > 0, do: "#{h}:#{pad.(m)}:#{pad.(s)}", else: "#{m}:#{pad.(s)}"
  end

  defp format_duration(_), do: nil

  defp format_size(nil), do: ""
  defp format_size(bytes) when bytes < 1024, do: "#{bytes} B"
  defp format_size(bytes) when bytes < 1_048_576, do: "#{Float.round(bytes / 1024, 1)} KB"

  defp format_size(bytes) when bytes < 1_073_741_824,
    do: "#{Float.round(bytes / 1_048_576, 1)} MB"

  defp format_size(bytes), do: "#{Float.round(bytes / 1_073_741_824, 2)} GB"

  defp relative_time(datetime) do
    seconds = DateTime.diff(DateTime.utc_now(), datetime)

    cond do
      seconds < 60 -> "just now"
      seconds < 3600 -> "#{div(seconds, 60)}m ago"
      seconds < 86_400 -> "#{div(seconds, 3600)}h ago"
      seconds < 7 * 86_400 -> "#{div(seconds, 86_400)}d ago"
      true -> Calendar.strftime(datetime, "%b %-d, %Y")
    end
  end

  defp upload_error_text(:too_large), do: "That file is larger than 2 GB."
  defp upload_error_text(:too_many_files), do: "Add at most 20 files at a time."
  defp upload_error_text(:not_accepted), do: "That file type isn't accepted."
  defp upload_error_text(error), do: "Upload failed: #{inspect(error)}"

  defp changeset_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _opts} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end
end
