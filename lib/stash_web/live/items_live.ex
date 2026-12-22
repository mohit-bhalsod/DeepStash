defmodule StashWeb.ItemsLive do
  @moduledoc """
  The main page: save links, notes and files, then search and filter them.
  """
  use StashWeb, :live_view

  alias Stash.{AccessKey, Capture, Items}
  alias Stash.Items.Item
  alias StashWeb.{Network, QRCode}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Items.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "Deep Stash")
     |> assign(:capture_form, capture_form())
     |> assign(:capture_details?, false)
     |> assign(:capture_draft, new_draft())
     |> assign(:paste_form, to_form(%{"text" => "", "tags" => ""}, as: :paste))
     |> assign(:viewing, nil)
     |> assign(:upload_form, to_form(%{}, as: :upload))
     |> assign(:editing_id, nil)
     |> assign(:edit_draft, nil)
     |> assign(:progress, %{})
     |> assign(:phone, nil)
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

  defp capture_form(params \\ %{}) do
    to_form(Map.merge(%{"text" => "", "description" => "", "tag_query" => ""}, params),
      as: :capture
    )
  end

  # What is being written about an item: its description and tags, plus the
  # tag being typed (`query`), which is added on save if it wasn't yet.
  defp new_draft(description \\ nil, tags \\ []) do
    %{description: description || "", tags: tags, query: ""}
  end

  # A note's own text can be edited too; other kinds have no `body` in the draft.
  defp edit_draft(%Item{kind: "note"} = item),
    do: item.user_description |> new_draft(item.tags) |> Map.put(:body, item.body)

  defp edit_draft(item), do: new_draft(item.user_description, item.tags)

  defp put_body(draft, %{"body" => body}) when is_map_key(draft, :body), do: %{draft | body: body}
  defp put_body(draft, _params), do: draft

  defp draft_tags(draft), do: Enum.uniq(draft.tags ++ Items.normalize_tags(draft.query))

  ## Saving

  @impl true
  def handle_event("capture_change", %{"capture" => params}, socket) do
    draft =
      socket.assigns.capture_draft
      |> Map.put(:description, params["description"] || "")
      |> Map.put(:query, params["tag_query"] || "")

    {:noreply,
     socket |> assign(:capture_form, capture_form(params)) |> assign(:capture_draft, draft)}
  end

  def handle_event("capture", %{"capture" => params}, socket) do
    draft =
      if socket.assigns.capture_details?,
        do: %{socket.assigns.capture_draft | query: params["tag_query"] || ""},
        else: new_draft()

    description = if socket.assigns.capture_details?, do: params["description"]

    case Capture.save(params["text"] || "", draft_tags(draft), description: description) do
      {:ok, _item} ->
        {:noreply,
         socket
         |> assign(:capture_form, capture_form())
         |> assign(:capture_details?, false)
         |> assign(:capture_draft, new_draft())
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

  def handle_event("save_paste", %{"paste" => params}, socket) do
    case Capture.save_verbatim(params["text"] || "", Items.normalize_tags(params["tags"])) do
      {:ok, _item} ->
        {:noreply,
         socket
         |> push_event("clear-input", %{id: "paste-input"})
         |> push_event("clear-input", %{id: "paste-tags"})
         |> push_event("js-exec", %{id: "paste-dialog", attr: "data-close"})
         |> load_items()}

      {:error, :empty} ->
        {:noreply, put_flash(socket, :error, "There is no text to save yet.")}

      {:error, {:duplicate, item}} ->
        {:noreply, put_flash(socket, :info, "Already saved: #{item.title}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, "Could not save: #{changeset_error(changeset)}")}
    end
  end

  def handle_event("toggle_capture_details", _params, socket) do
    # Closing throws the details away so nothing is applied unseen.
    {:noreply,
     socket
     |> update(:capture_details?, &(!&1))
     |> assign(:capture_draft, new_draft())
     |> assign(
       :capture_form,
       capture_form(%{"text" => socket.assigns.capture_form[:text].value || ""})
     )}
  end

  def handle_event("validate_upload", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :files, ref)}

  ## Searching and filtering

  def handle_event("search", %{"search" => %{"q" => q}}, socket) do
    {:noreply, push_patch(socket, to: filter_path(socket.assigns.filters, q: q), replace: true)}
  end

  ## Viewing in full

  def handle_event("view", %{"id" => id}, socket) do
    {:noreply, assign(socket, :viewing, Items.get_item(id))}
  end

  def handle_event("close_view", _params, socket), do: {:noreply, assign(socket, :viewing, nil)}

  ## Editing

  def handle_event("edit", %{"id" => id}, socket) do
    item = Items.get_item!(id)

    {:noreply,
     socket
     |> assign(editing_id: item.id, edit_draft: edit_draft(item))
     |> load_items()}
  end

  def handle_event("cancel_edit", _params, socket) do
    {:noreply, socket |> assign(editing_id: nil, edit_draft: nil) |> load_items()}
  end

  def handle_event("edit_change", %{"details" => params}, socket) do
    update_edit_draft(socket, fn draft ->
      put_body(
        %{draft | description: params["description"] || "", query: params["tag_query"] || ""},
        params
      )
    end)
  end

  def handle_event("save_details", %{"details" => params}, socket) do
    %{editing_id: id, edit_draft: draft} = socket.assigns

    if draft do
      draft = %{draft | query: params["tag_query"] || ""}

      attrs =
        params |> Map.take(["description", "body"]) |> Map.put("tags", draft_tags(draft))

      case id |> Items.get_item!() |> Items.update_details(attrs) do
        {:ok, _item} ->
          {:noreply, socket |> assign(editing_id: nil, edit_draft: nil) |> load_items()}

        # The form stays open so nothing written is lost
        {:error, changeset} ->
          {:noreply, put_flash(socket, :error, "Could not save: #{edit_error(changeset)}")}
      end
    else
      {:noreply, socket}
    end
  end

  ## Picking tags (both in the capture details and when editing an item)

  def handle_event("add_tag", %{"scope" => scope, "tag" => tag}, socket) do
    change_tags(socket, scope, fn draft ->
      %{draft | tags: Enum.uniq(draft.tags ++ Items.normalize_tags(tag)), query: ""}
    end)
  end

  def handle_event("remove_tag", %{"scope" => scope, "tag" => tag}, socket) do
    change_tags(socket, scope, fn draft -> %{draft | tags: List.delete(draft.tags, tag)} end)
  end

  def handle_event("remove_last_tag", %{"scope" => scope}, socket) do
    change_tags(socket, scope, fn draft -> %{draft | tags: Enum.drop(draft.tags, -1)} end)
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

  ## Opening Stash on a phone

  def handle_event("open_phone", _params, socket) do
    {:noreply, assign(socket, :phone, phone_dialog(Network.phone_access(), nil))}
  end

  def handle_event("close_phone", _params, socket), do: {:noreply, assign(socket, :phone, nil)}

  def handle_event("pick_address", %{"address" => address}, socket) do
    %{phone: phone} = socket.assigns

    if phone && address in phone.access.addresses do
      {:noreply, assign(socket, :phone, phone_dialog(phone.access, address))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("reset_key", _params, socket) do
    AccessKey.reset()

    {:noreply,
     socket
     |> assign(:phone, phone_dialog(Network.phone_access(), nil))
     |> put_flash(:info, "New access key made. Scan the code again on your phone.")}
  end

  ## Draft helpers

  defp change_tags(socket, "capture", fun) do
    draft = fun.(socket.assigns.capture_draft)

    {:noreply,
     socket
     |> assign(:capture_draft, draft)
     |> assign(
       :capture_form,
       capture_form(%{
         "text" => socket.assigns.capture_form[:text].value || "",
         "description" => draft.description,
         "tag_query" => draft.query
       })
     )}
  end

  defp change_tags(socket, "edit", fun), do: update_edit_draft(socket, fun)

  # Only the item being edited is drawn again, not the whole list.
  defp update_edit_draft(%{assigns: %{edit_draft: nil}} = socket, _fun), do: {:noreply, socket}

  defp update_edit_draft(socket, fun) do
    socket = update(socket, :edit_draft, fun)

    case Items.get_item(socket.assigns.editing_id) do
      %Item{} = item -> {:noreply, stream_insert(socket, :items, item)}
      nil -> {:noreply, assign(socket, editing_id: nil, edit_draft: nil)}
    end
  end

  ## Uploads and live updates

  defp handle_progress(:files, entry, socket) do
    if entry.done? do
      {tags, opts} = upload_details(socket.assigns)

      result =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok, Items.create_file(path, entry.client_name, entry.client_type, tags, opts)}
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

  # Files added while the capture details are open get those details too.
  defp upload_details(%{capture_details?: true, capture_draft: draft}),
    do: {draft_tags(draft), [description: draft.description]}

  defp upload_details(_assigns), do: {[], []}

  @impl true
  def handle_info({event, %Item{} = item}, socket) when event in [:item_saved, :item_deleted] do
    {:noreply, socket |> refresh_viewing(event, item) |> load_items()}
  end

  # Re-insert only the downloading item so its progress bar moves.
  def handle_info({:media_progress, id, pct}, socket) do
    socket = update(socket, :progress, &Map.put(&1, id, pct))

    case Items.get_item(id) do
      %Item{} = item -> {:noreply, stream_insert(socket, :items, item)}
      nil -> {:noreply, socket}
    end
  end

  # Keeps the open view dialog in step with changes to its item.
  defp refresh_viewing(
         %{assigns: %{viewing: %Item{id: id}}} = socket,
         event,
         %Item{id: id} = item
       ) do
    assign(socket, :viewing, if(event == :item_saved, do: item))
  end

  defp refresh_viewing(socket, _event, _item), do: socket

  # Everything the phone dialog shows. `address` picks one of several
  # network addresses; the first (most likely) is used otherwise.
  defp phone_dialog(access, address) do
    key = AccessKey.get()
    address = address || List.first(access.addresses)

    {qr, base_url} =
      if address && is_nil(access.problem) do
        {:ok, code} = QRCode.encode(Network.phone_url(address, access.port, key))
        {QRCode.to_svg(code), "http://#{address}:#{access.port}"}
      else
        {nil, nil}
      end

    %{access: access, address: address, qr: qr, base_url: base_url, key: key}
  end

  ## Page

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <:actions>
        <button
          type="button"
          id="phone-button"
          phx-click="open_phone"
          title="Open on your phone"
          aria-label="Open on your phone"
          class="grid size-9 cursor-pointer place-items-center rounded-full text-base-content/60 transition hover:bg-base-200 hover:text-base-content active:scale-95"
        >
          <.icon name="hero-qr-code" class="size-5" />
        </button>
      </:actions>

      <.phone_dialog :if={@phone} phone={@phone} />
      <.paste_dialog form={@paste_form} />
      <.view_dialog :if={@viewing} item={@viewing} />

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
            phx-change="capture_change"
            class="space-y-3 [&_.fieldset]:mb-0"
          >
            <div class="flex items-start gap-2">
              <div class="flex-1">
                <.input
                  field={@capture_form[:text]}
                  id="capture-input"
                  placeholder="Paste a link or type a note. Add #tags at the end."
                  autocomplete="off"
                  autofocus
                  phx-debounce="blur"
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
            </div>

            <div
              :if={@capture_details?}
              id="capture-details"
              class="space-y-4 rounded-box border border-base-300 bg-base-200/40 p-4"
              phx-mounted={
                JS.transition(
                  {"ease-out duration-200", "opacity-0 -translate-y-1", "opacity-100 translate-y-0"}
                )
              }
            >
              <.description_input field={@capture_form[:description]} id="capture-description" />
              <.tag_input
                id="capture-tags"
                scope="capture"
                field={@capture_form[:tag_query]}
                draft={@capture_draft}
                all_tags={@tags}
              />
              <p class="flex items-center gap-1.5 text-xs text-base-content/50">
                <.icon name="hero-information-circle" class="size-4" />
                Used for the link or note you save next, and for files you add while this is open.
              </p>
            </div>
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
            <button
              type="button"
              id="paste-button"
              phx-click={open_paste()}
              class="inline-flex cursor-pointer items-center gap-1.5 rounded-field border border-base-300 px-3 py-1.5 font-medium text-base-content/80 transition hover:border-base-content/30 hover:bg-base-200 active:scale-[0.98]"
            >
              <.icon name="hero-clipboard-document" class="size-4" /> Paste text
            </button>
            <span>or drop files on this page</span>
            <button
              type="button"
              id="capture-details-toggle"
              phx-click="toggle_capture_details"
              aria-expanded={to_string(@capture_details?)}
              aria-controls="capture-details"
              class="ml-auto inline-flex cursor-pointer items-center gap-1.5 rounded-field px-2.5 py-1.5 font-medium text-base-content/70 transition hover:bg-base-200 hover:text-base-content active:scale-[0.98]"
            >
              <%= if @capture_details? do %>
                <.icon name="hero-x-mark" class="size-4" /> Remove description & tags
              <% else %>
                <.icon name="hero-tag" class="size-4" /> Add description & tags
              <% end %>
            </button>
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
            edit={if(@editing_id == item.id, do: @edit_draft)}
            edit_form={if(@editing_id == item.id, do: details_form(@edit_draft))}
            all_tags={@tags}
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
  attr :edit, :map, default: nil, doc: "the draft being edited, when this item is"
  attr :edit_form, :any, default: nil
  attr :all_tags, :list, default: []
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
              id={"view-#{@item.id}"}
              phx-click={JS.push_focus() |> JS.push("view")}
              phx-value-id={@item.id}
              title="View in full"
              aria-label="View in full"
              class="rounded p-1.5 text-base-content/50 hover:bg-base-200 hover:text-base-content"
            >
              <.icon name="hero-eye" class="size-4" />
            </button>
            <button
              :if={!@edit}
              type="button"
              id={"edit-#{@item.id}"}
              phx-click="edit"
              phx-value-id={@item.id}
              title={edit_label(@item)}
              aria-label={edit_label(@item)}
              class="rounded p-1.5 text-base-content/50 hover:bg-base-200 hover:text-base-content"
            >
              <.icon name="hero-pencil-square" class="size-4" />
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

        <p
          :if={@item.user_description && !@edit}
          id={"description-#{@item.id}"}
          class="line-clamp-4 whitespace-pre-line break-words border-l-2 border-primary/40 pl-2.5 text-sm text-base-content/85"
        >
          {@item.user_description}
        </p>

        <p :if={@item.snippet} class="line-clamp-3 text-sm text-base-content/75">
          <%= for {kind, text} <- highlight(@item.snippet) do %>
            <mark
              :if={kind == :mark}
              class="rounded-sm bg-warning/30 px-0.5 text-base-content"
            >{text}</mark><span :if={kind == :text}>{text}</span>
          <% end %>
        </p>
        <p
          :if={!@item.snippet && preview(@item) && !(@edit && @item.kind == "note")}
          class="line-clamp-3 whitespace-pre-line text-sm text-base-content/75"
        >
          {preview(@item)}
        </p>

        <.form
          :if={@edit}
          for={@edit_form}
          id={"details-form-#{@item.id}"}
          phx-change="edit_change"
          phx-submit="save_details"
          phx-window-keydown="cancel_edit"
          phx-key="Escape"
          class="!mt-3 space-y-4 rounded-box border border-base-300 bg-base-200/40 p-4 [&_.fieldset]:mb-0"
          phx-mounted={
            JS.transition(
              {"ease-out duration-200", "opacity-0 -translate-y-1", "opacity-100 translate-y-0"}
            )
          }
        >
          <.input
            :if={@item.kind == "note"}
            field={@edit_form[:body]}
            id={"body-input-#{@item.id}"}
            type="textarea"
            label="Text"
            required
            autofocus
            spellcheck="false"
            phx-debounce="300"
            class="field-sizing-content max-h-[60vh] min-h-32 w-full resize-y whitespace-pre-wrap rounded-field border border-base-300 bg-base-100 px-3 py-2 font-mono text-sm leading-relaxed outline-none transition [tab-size:4] focus:border-primary focus:ring-4 focus:ring-primary/15"
          />
          <.description_input
            field={@edit_form[:description]}
            id={"description-input-#{@item.id}"}
            autofocus={@item.kind != "note"}
          />
          <.tag_input
            id={"tags-#{@item.id}"}
            scope="edit"
            field={@edit_form[:tag_query]}
            draft={@edit}
            all_tags={@all_tags}
          />
          <div class="flex items-center justify-end gap-2">
            <button
              type="button"
              id={"cancel-edit-#{@item.id}"}
              phx-click="cancel_edit"
              class="cursor-pointer rounded-field px-3 py-1.5 text-sm text-base-content/60 transition hover:bg-base-200 hover:text-base-content"
            >
              Cancel
            </button>
            <button
              type="submit"
              id={"save-details-#{@item.id}"}
              class="cursor-pointer rounded-field bg-primary px-4 py-1.5 text-sm font-medium text-primary-content shadow-sm transition hover:brightness-110 active:scale-[0.98] phx-submit-loading:opacity-60"
            >
              Save
            </button>
          </div>
        </.form>

        <div :if={!@edit && @item.tags != []} class="flex flex-wrap gap-1.5 pt-1">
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

  attr :field, Phoenix.HTML.FormField, required: true
  attr :id, :string, required: true
  attr :rest, :global, include: ~w(autofocus)

  defp description_input(assigns) do
    ~H"""
    <.input
      field={@field}
      id={@id}
      type="textarea"
      label="Description"
      rows="2"
      maxlength={Item.max_description()}
      placeholder="What is this, and why did you save it?"
      phx-debounce="300"
      class="w-full resize-y rounded-field border border-base-300 bg-base-100 px-3 py-2 text-sm outline-none transition placeholder:text-base-content/40 focus:border-primary focus:ring-4 focus:ring-primary/15"
      {@rest}
    />
    """
  end

  attr :id, :string, required: true

  attr :scope, :string,
    required: true,
    doc: ~s("capture" or "edit": whose draft the tags belong to)

  attr :field, Phoenix.HTML.FormField, required: true, doc: "the tag being typed"
  attr :draft, :map, required: true
  attr :all_tags, :list, required: true, doc: "`{tag, count}` for every tag in use"

  # Picks tags as removable chips. Suggests tags already used on other items so
  # the same ones get reused; Enter or a comma adds what was typed.
  defp tag_input(assigns) do
    query = assigns.draft.query |> Items.normalize_tags() |> List.last()

    assigns =
      assigns
      |> assign(:input_id, "#{assigns.id}-input")
      |> assign(:suggestions, tag_suggestions(assigns.all_tags, assigns.draft.tags, query))
      |> assign(:new_tag, new_tag(assigns.all_tags, assigns.draft.tags, query))
      |> assign(:query, query)

    ~H"""
    <div id={@id} class="space-y-2">
      <label for={@input_id} class="label mb-1">Tags</label>
      <div class="flex flex-wrap items-center gap-1.5 rounded-field border border-base-300 bg-base-100 px-2 py-1.5 transition focus-within:border-primary focus-within:ring-4 focus-within:ring-primary/15 [&_.fieldset]:mb-0">
        <span
          :for={tag <- @draft.tags}
          id={"#{@id}-tag-#{tag}"}
          class="inline-flex items-center gap-0.5 rounded-full bg-primary/10 py-0.5 pl-2.5 pr-0.5 text-sm text-base-content"
        >
          #{tag}
          <button
            type="button"
            id={"#{@id}-remove-#{tag}"}
            phx-click={
              JS.push("remove_tag", value: %{scope: @scope, tag: tag})
              |> JS.focus(to: "##{@input_id}")
            }
            aria-label={"Remove tag #{tag}"}
            class="grid size-5 cursor-pointer place-items-center rounded-full text-base-content/50 transition hover:bg-primary/20 hover:text-base-content"
          >
            <.icon name="hero-x-mark-micro" class="size-3.5" />
          </button>
        </span>
        <div class="min-w-32 flex-1">
          <.input
            field={@field}
            id={@input_id}
            phx-hook=".TagInput"
            data-scope={@scope}
            phx-debounce="150"
            autocomplete="off"
            placeholder={if(@draft.tags == [], do: "Type a tag, then Enter", else: "Add another")}
            class="w-full border-0 bg-transparent px-1 py-1 text-sm outline-none placeholder:text-base-content/40"
          />
        </div>
      </div>
      <div
        :if={@suggestions != [] or @new_tag}
        id={"#{@id}-suggestions"}
        class="flex flex-wrap items-center gap-1.5 text-sm"
      >
        <span class="mr-0.5 text-xs text-base-content/50">
          {if(@query, do: "Matching tags", else: "Your tags")}
        </span>
        <button
          :for={{tag, n} <- @suggestions}
          type="button"
          id={"#{@id}-suggest-#{tag}"}
          phx-click={
            JS.push("add_tag", value: %{scope: @scope, tag: tag}) |> JS.focus(to: "##{@input_id}")
          }
          class="inline-flex cursor-pointer items-center gap-1 rounded-full border border-base-300 bg-base-100 px-2.5 py-0.5 text-base-content/75 transition hover:border-primary hover:text-base-content active:scale-95"
        >
          #{tag} <span class="text-xs tabular-nums opacity-50">{n}</span>
        </button>
        <button
          :if={@new_tag}
          type="button"
          id={"#{@id}-create"}
          phx-click={
            JS.push("add_tag", value: %{scope: @scope, tag: @new_tag})
            |> JS.focus(to: "##{@input_id}")
          }
          class="inline-flex cursor-pointer items-center gap-1 rounded-full border border-dashed border-primary/50 px-2.5 py-0.5 text-base-content/75 transition hover:border-primary hover:bg-primary/5 hover:text-base-content active:scale-95"
        >
          <.icon name="hero-plus-micro" class="size-3.5" /> New tag #{@new_tag}
        </button>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".TagInput">
      export default {
        mounted() {
          this.el.addEventListener("keydown", e => {
            const value = this.el.value.trim()
            const scope = this.el.dataset.scope

            if ((e.key === "Enter" || e.key === ",") && value !== "") {
              // Add the typed tag instead of submitting the form
              e.preventDefault()
              this.pushEvent("add_tag", {scope, tag: value})
              this.clear()
            } else if (e.key === ",") {
              e.preventDefault()
            } else if (e.key === "Backspace" && this.el.value === "") {
              this.pushEvent("remove_last_tag", {scope})
            }
          })
        },
        // LiveView leaves a focused input's value alone, so empty it here and
        // tell the form, which keeps the server's copy of the query in step.
        clear() {
          this.el.value = ""
          this.el.dispatchEvent(new Event("input", {bubbles: true}))
        }
      }
    </script>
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

  attr :form, :any, required: true

  # A window-sized place for long text. It is always on the page and is shown
  # and hidden in the browser, so closing it or losing the connection doesn't
  # throw away what was pasted. The server only sees the text on save.
  defp paste_dialog(assigns) do
    ~H"""
    <div
      id="paste-dialog"
      role="dialog"
      aria-modal="true"
      aria-labelledby="paste-dialog-title"
      phx-hook=".Dialog"
      data-close={close_paste()}
      class="fixed inset-0 z-50 hidden bg-base-100"
    >
      <.focus_wrap id="paste-dialog-focus" class="flex min-h-0 flex-1 flex-col">
        <.form
          for={@form}
          id="paste-form"
          phx-submit="save_paste"
          class="flex min-h-0 flex-1 flex-col gap-3 p-4 sm:p-6"
        >
          <div class="flex items-start justify-between gap-4">
            <div>
              <h2 id="paste-dialog-title" class="text-lg font-semibold tracking-tight">
                Paste text
              </h2>
              <p class="text-sm text-base-content/60">
                Saved exactly as it is, with every space and line break.
              </p>
            </div>
            <button
              type="button"
              id="paste-close"
              phx-click={close_paste()}
              aria-label="Close"
              class="-m-1.5 cursor-pointer rounded-full p-1.5 text-base-content/50 transition hover:bg-base-200 hover:text-base-content"
            >
              <.icon name="hero-x-mark" class="size-5" />
            </button>
          </div>

          <div
            id="paste-text-field"
            phx-update="ignore"
            class="min-h-0 flex-1 [&_.fieldset]:mb-0 [&_.fieldset]:block [&_.fieldset]:h-full [&_label]:block [&_label]:h-full"
          >
            <.input
              field={@form[:text]}
              id="paste-input"
              type="textarea"
              aria-label="Text to save"
              placeholder="Paste or type here"
              required
              spellcheck="false"
              class="block size-full resize-none whitespace-pre-wrap rounded-field border border-base-300 bg-base-100 p-4 font-mono text-base leading-relaxed shadow-sm outline-none transition [tab-size:4] placeholder:text-base-content/40 focus:border-primary focus:ring-4 focus:ring-primary/15 sm:text-sm"
            />
          </div>

          <div class="flex items-center gap-2">
            <div id="paste-tags-field" phx-update="ignore" class="min-w-0 flex-1 [&_.fieldset]:mb-0">
              <.input
                field={@form[:tags]}
                id="paste-tags"
                aria-label="Tags, separated by commas"
                placeholder="Tags, separated by commas"
                autocomplete="off"
                class="w-full max-w-md rounded-field border border-base-300 bg-base-100 px-3 py-2.5 text-base outline-none transition placeholder:text-base-content/40 focus:border-primary focus:ring-4 focus:ring-primary/15 sm:text-sm"
              />
            </div>
            <span class="hidden text-xs text-base-content/50 sm:inline">Ctrl+Enter to save</span>
            <button
              type="submit"
              id="paste-submit"
              class="cursor-pointer rounded-field bg-primary px-5 py-2.5 font-medium text-primary-content shadow-sm transition hover:brightness-110 active:scale-[0.98] phx-submit-loading:opacity-60"
            >
              Save
            </button>
          </div>
        </.form>
      </.focus_wrap>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".Dialog">
      export default {
        mounted() {
          // Listens before LiveView does, so Escape closes only this dialog and
          // doesn't also cancel an edit on the page behind it.
          this.onKeydown = e => {
            if (this.el.getClientRects().length === 0) return

            if (e.key === "Escape") {
              e.preventDefault()
              e.stopImmediatePropagation()
              this.js().exec(this.el.dataset.close)
            } else if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) {
              const form = this.el.querySelector("form")
              if (form) {
                e.preventDefault()
                form.requestSubmit()
              }
            }
          }
          window.addEventListener("keydown", this.onKeydown, true)
        },
        destroyed() {
          window.removeEventListener("keydown", this.onKeydown, true)
        }
      }
    </script>
    """
  end

  defp open_paste do
    JS.push_focus()
    |> JS.show(
      to: "#paste-dialog",
      display: "flex",
      transition: {"ease-out duration-200", "opacity-0", "opacity-100"}
    )
    |> JS.focus(to: "#paste-input")
  end

  defp close_paste do
    JS.hide(
      to: "#paste-dialog",
      transition: {"ease-in duration-150", "opacity-100", "opacity-0"},
      time: 150
    )
    |> JS.pop_focus()
  end

  attr :item, Item, required: true

  # Everything about one item in full, where the list cuts it short.
  defp view_dialog(assigns) do
    ~H"""
    <div
      id="view-dialog"
      role="dialog"
      aria-modal="true"
      aria-labelledby="view-dialog-title"
      phx-hook=".Dialog"
      data-close={close_view()}
      class="fixed inset-0 z-50 flex items-end justify-center p-4 sm:items-center"
    >
      <div
        class="absolute inset-0 bg-base-content/25 backdrop-blur-[2px]"
        phx-click={close_view()}
        phx-mounted={JS.transition({"ease-out duration-200", "opacity-0", "opacity-100"})}
        aria-hidden="true"
      />
      <.focus_wrap
        id="view-dialog-focus"
        class="relative flex max-h-full w-full max-w-3xl flex-col rounded-box border border-base-300 bg-base-100 shadow-2xl"
        phx-mounted={
          JS.transition(
            {"ease-out duration-200", "opacity-0 translate-y-3 sm:scale-95",
             "opacity-100 translate-y-0 sm:scale-100"}
          )
        }
      >
        <div class="flex items-start justify-between gap-4 border-b border-base-300 p-5">
          <div class="min-w-0">
            <h2
              id="view-dialog-title"
              class="line-clamp-3 text-lg font-semibold leading-snug tracking-tight [overflow-wrap:anywhere]"
            >
              {@item.title}
            </h2>
            <p class="mt-0.5 text-xs text-base-content/55">{source(@item)}</p>
          </div>
          <button
            type="button"
            id="view-close"
            phx-click={close_view()}
            aria-label="Close"
            class="-m-1.5 cursor-pointer rounded-full p-1.5 text-base-content/50 transition hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <div
          id="view-content"
          tabindex="0"
          class="min-h-0 space-y-5 overflow-y-auto overscroll-contain p-5 outline-none"
        >
          <.view_section :if={@item.kind == "link"} id="view-url" label="Link" text={@item.url}>
            <a
              href={@item.url}
              target="_blank"
              rel="noopener noreferrer"
              class="text-sm underline decoration-base-content/30 underline-offset-2 transition [overflow-wrap:anywhere] hover:decoration-base-content"
            >{@item.url}</a>
          </.view_section>
          <.view_section
            :if={@item.user_description}
            id="view-user-description"
            label="Your description"
            text={@item.user_description}
          />
          <.view_section
            :if={@item.description}
            id="view-description"
            label="From the page"
            text={@item.description}
          />
          <.view_section
            :if={@item.body}
            id="view-body"
            label={body_label(@item)}
            text={@item.body}
            mono
          />
          <a
            :if={@item.kind == "file"}
            id="view-open-file"
            href={href(@item)}
            target="_blank"
            class="inline-flex items-center gap-1.5 rounded-field border border-base-300 px-3 py-1.5 text-sm font-medium transition hover:border-primary active:scale-[0.98]"
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-4" /> Open file
          </a>
        </div>
      </.focus_wrap>
    </div>
    """
  end

  defp body_label(%Item{kind: "file"}), do: "Text in this file"
  defp body_label(%Item{kind: "link"}), do: "Text on the page"
  defp body_label(_), do: "Text"

  defp close_view, do: JS.push("close_view") |> JS.pop_focus()

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :text, :string, required: true
  attr :mono, :boolean, default: false
  slot :inner_block, doc: "shown instead of the plain text"

  defp view_section(assigns) do
    ~H"""
    <section>
      <div class="mb-1.5 flex items-center justify-between gap-3">
        <h3 class="text-xs font-medium text-base-content/55">{@label}</h3>
        <button
          type="button"
          id={"#{@id}-copy"}
          phx-hook=".CopyText"
          data-target={@id}
          class="cursor-pointer rounded-field border border-base-300 px-2.5 py-1 text-xs font-medium transition hover:border-primary active:scale-95"
        >
          <span data-label>Copy</span>
        </button>
      </div>
      <%!-- No whitespace may be added around the text: it is shown, and copied, as is --%>
      <div
        id={@id}
        phx-no-format
        class={[
          "whitespace-pre-wrap text-sm leading-relaxed [overflow-wrap:anywhere] [tab-size:4]",
          @mono && "rounded-field bg-base-200/60 p-3 font-mono"
        ]}
      ><%= if @inner_block != [] do %>{render_slot(@inner_block)}<% else %>{@text}<% end %></div>
    </section>
    """
  end

  attr :phone, :map, required: true

  defp phone_dialog(assigns) do
    ~H"""
    <div
      id="phone-dialog"
      role="dialog"
      aria-modal="true"
      aria-labelledby="phone-dialog-title"
      phx-window-keydown="close_phone"
      phx-key="Escape"
      class="fixed inset-0 z-50 flex items-end justify-center p-4 sm:items-center"
    >
      <div
        class="absolute inset-0 bg-base-content/25 backdrop-blur-[2px]"
        phx-click="close_phone"
        phx-mounted={JS.transition({"ease-out duration-200", "opacity-0", "opacity-100"})}
        aria-hidden="true"
      />
      <div
        class="relative w-full max-w-sm rounded-box border border-base-300 bg-base-100 p-6 shadow-2xl"
        phx-mounted={
          JS.transition(
            {"ease-out duration-200", "opacity-0 translate-y-3 sm:scale-95",
             "opacity-100 translate-y-0 sm:scale-100"}
          )
        }
      >
        <div class="flex items-start justify-between gap-4">
          <div>
            <h2 id="phone-dialog-title" class="text-lg font-semibold tracking-tight">
              Open on your phone
            </h2>
            <p class="text-sm text-base-content/60">
              Scan with your phone's camera to start using Stash there.
            </p>
          </div>
          <button
            type="button"
            id="phone-dialog-close"
            phx-click="close_phone"
            aria-label="Close"
            class="-m-1.5 cursor-pointer rounded-full p-1.5 text-base-content/50 transition hover:bg-base-200 hover:text-base-content"
          >
            <.icon name="hero-x-mark" class="size-5" />
          </button>
        </div>

        <%= if @phone.qr do %>
          <div
            id="phone-qr"
            class="mx-auto mt-5 w-56 overflow-hidden rounded-xl bg-white p-1 shadow-sm ring-1 ring-base-300"
          >
            {Phoenix.HTML.raw(@phone.qr)}
          </div>
          <p id="phone-url" class="mt-3 text-center font-mono text-sm text-base-content/70">
            {@phone.base_url}
          </p>
          <div
            :if={length(@phone.access.addresses) > 1}
            id="phone-addresses"
            class="mt-2 flex flex-wrap justify-center gap-1.5 text-xs"
          >
            <span class="py-1 text-base-content/50">Not working? Try</span>
            <button
              :for={address <- @phone.access.addresses}
              :if={address != @phone.address}
              type="button"
              phx-click="pick_address"
              phx-value-address={address}
              class="cursor-pointer rounded-full border border-base-300 px-2.5 py-1 font-mono transition hover:border-primary"
            >
              {address}
            </button>
          </div>
        <% else %>
          <div
            id="phone-problem"
            class="mt-5 rounded-box border border-warning/40 bg-warning/10 p-4 text-sm"
          >
            <p class="flex items-center gap-2 font-medium">
              <.icon name="hero-exclamation-triangle" class="size-5 shrink-0 text-warning" />
              {problem_title(@phone.access.problem)}
            </p>
            <p class="mt-1.5 text-base-content/75">{problem_text(@phone.access.problem)}</p>
          </div>
        <% end %>

        <p
          id="phone-network-note"
          class="mt-5 flex gap-2.5 rounded-box bg-base-200/70 p-3 text-sm text-base-content/75"
        >
          <.icon name="hero-wifi" class="mt-0.5 size-4 shrink-0 text-base-content/50" />
          <span>
            This only works if your phone and this computer are on the same network
            (for example the same Wi-Fi).
          </span>
        </p>

        <details id="access-key" class="group mt-4 text-sm">
          <summary class="flex cursor-pointer list-none items-center gap-1.5 text-base-content/60 transition hover:text-base-content">
            <.icon
              name="hero-chevron-right-mini"
              class="size-4 transition-transform group-open:rotate-90"
            /> Access key for the browser extension and Windows scripts
          </summary>
          <div class="mt-2 space-y-2">
            <div class="flex gap-2">
              <input
                id="access-key-value"
                type="text"
                readonly
                value={@phone.key}
                aria-label="Access key"
                class="min-w-0 flex-1 rounded-field border border-base-300 bg-base-200/50 px-2.5 py-1.5 font-mono text-xs outline-none focus:border-primary"
              />
              <button
                type="button"
                id="copy-access-key"
                phx-hook=".CopyText"
                data-target="access-key-value"
                class="cursor-pointer rounded-field border border-base-300 px-3 py-1.5 text-xs font-medium transition hover:border-primary active:scale-95"
              >
                <span data-label>Copy</span>
              </button>
            </div>
            <button
              type="button"
              id="reset-access-key"
              phx-click="reset_key"
              data-confirm="Make a new key? Phones are signed out, and the extension and Windows scripts need the new key."
              class="cursor-pointer text-xs text-base-content/50 underline-offset-2 transition hover:text-error hover:underline"
            >
              Make a new key
            </button>
          </div>
        </details>
      </div>
    </div>
    <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyText">
      export default {
        mounted() {
          this.el.addEventListener("click", async () => {
            // An input, or any element whose text is copied
            const target = document.getElementById(this.el.dataset.target)
            const label = this.el.querySelector("[data-label]")
            try {
              await navigator.clipboard.writeText(target.value ?? target.textContent)
            } catch (_e) {
              // Plain http on another device: the Clipboard API isn't available
              if (target.select) target.select()
              else window.getSelection().selectAllChildren(target)
              document.execCommand("copy")
            }
            label.textContent = "Copied"
            clearTimeout(this.timer)
            this.timer = setTimeout(() => (label.textContent = "Copy"), 1500)
          })
        }
      }
    </script>
    """
  end

  defp problem_title(:loopback_only), do: "Stash only accepts this computer"
  defp problem_title(:wsl_nat), do: "Your phone can't reach Stash inside WSL"
  defp problem_title(:no_network), do: "No network connection found"

  defp problem_text(:loopback_only),
    do:
      "It was started with STASH_LOCAL_ONLY. Start it without that setting to use it on a phone."

  defp problem_text(:wsl_nat),
    do:
      "WSL keeps its network private to Windows by default. Turn on mirrored networking " <>
        "(see “Phone access” in the README), restart WSL, and start Stash again."

  defp problem_text(:no_network),
    do: "Connect this computer to Wi-Fi or a network cable, then open this again."

  ## Helpers

  defp details_form(draft) do
    to_form(
      %{
        "body" => draft[:body],
        "description" => draft.description,
        "tag_query" => draft.query
      },
      as: :details
    )
  end

  defp edit_label(%Item{kind: "note"}), do: "Edit text, description and tags"
  defp edit_label(_), do: "Edit description and tags"

  defp edit_error(changeset) do
    if changeset.errors[:body],
      do: "a note needs some text",
      else: changeset_error(changeset)
  end

  @max_suggestions 8

  # Tags in use that aren't picked yet. Without a query, the most used ones;
  # with one, those containing it, those starting with it first.
  defp tag_suggestions(all_tags, picked, query) do
    candidates = Enum.reject(all_tags, fn {tag, _n} -> tag in picked end)

    case query do
      nil ->
        Enum.take(candidates, @max_suggestions)

      query ->
        candidates
        |> Enum.filter(fn {tag, _n} -> String.contains?(tag, query) end)
        |> Enum.sort_by(fn {tag, n} -> {!String.starts_with?(tag, query), -n, tag} end)
        |> Enum.take(@max_suggestions)
    end
  end

  # The typed tag when it is not in use anywhere yet.
  defp new_tag(_all_tags, _picked, nil), do: nil

  defp new_tag(all_tags, picked, query) do
    if query in picked or List.keymember?(all_tags, query, 0), do: nil, else: query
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
    case (body || "") |> String.trim_leading() |> String.split("\n", parts: 2) do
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
