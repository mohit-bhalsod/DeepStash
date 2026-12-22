defmodule StashWeb.ItemsLiveTest do
  use StashWeb.ConnCase

  import Phoenix.LiveViewTest
  import Stash.Fixtures

  alias Stash.{Items, Vault}

  setup do
    on_exit(fn -> File.rm_rf(Vault.dir()) end)
    :ok
  end

  test "shows the empty state", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    assert has_element?(view, "#capture-form")
    assert has_element?(view, "#items-empty")
  end

  test "saves a note with trailing tags", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> form("#capture-form", capture: %{text: "Call the dentist #health #todo"})
    |> render_submit()

    [item] = Items.list_items()
    assert item.title == "Call the dentist"
    assert item.tags == ["health", "todo"]
    assert has_element?(view, "#items-#{item.id}", "Call the dentist")
    assert has_element?(view, "#tag-health")
  end

  test "saves a link and shows the fetched title", %{conn: conn} do
    stub_page(page_html("Fetched Title"))
    {:ok, view, _html} = live(conn, ~p"/")

    view
    |> form("#capture-form", capture: %{text: "https://example.com/post #read"})
    |> render_submit()

    [item] = Items.list_items()
    assert item.kind == "link"

    assert has_element?(
             view,
             "#items-#{item.id} a[href='https://example.com/post']",
             "Fetched Title"
           )
  end

  test "says when a link is already saved", %{conn: conn} do
    stub_page(page_html("Dup"))
    {:ok, _} = Items.create_link("https://example.com/dup")
    {:ok, view, _html} = live(conn, ~p"/")

    html =
      view
      |> form("#capture-form", capture: %{text: "https://example.com/dup"})
      |> render_submit()

    assert html =~ "Already saved"
    assert length(Items.list_items()) == 1
  end

  test "uploads a file and serves it back", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")

    upload =
      file_input(view, "#upload-form", :files, [
        %{name: "hello.txt", content: "hello from the vault", type: "text/plain"}
      ])

    render_upload(upload, "hello.txt")

    [item] = Items.list_items()
    assert item.original_filename == "hello.txt"
    assert has_element?(view, "#items-#{item.id}", "hello.txt")

    conn = get(conn, ~p"/items/#{item.id}/file")
    assert response(conn, 200) == "hello from the vault"
    assert get_resp_header(conn, "content-disposition") |> hd() =~ "inline"
  end

  test "HTML files are downloaded, never shown inline", %{conn: conn} do
    {:ok, item} =
      Items.create_file(tmp_file("page.html", "<script>x</script>"), "page.html", "text/html")

    conn = get(conn, ~p"/items/#{item.id}/file")
    assert get_resp_header(conn, "content-disposition") |> hd() =~ "attachment"
  end

  test "searches and filters through the URL", %{conn: conn} do
    {:ok, apple} = Items.create_note("Apple pie recipe", ["food"])
    {:ok, other} = Items.create_note("Bicycle repair", ["diy"])
    {:ok, view, _html} = live(conn, ~p"/")

    view |> form("#search-form", search: %{q: "apple"}) |> render_change()
    assert_patch(view, ~p"/?q=apple")
    assert has_element?(view, "#items-#{apple.id}")
    refute has_element?(view, "#items-#{other.id}")
    assert has_element?(view, "#items-#{apple.id} mark", "Apple")

    {:ok, view, _html} = live(conn, ~p"/?tag=diy")
    assert has_element?(view, "#items-#{other.id}")
    refute has_element?(view, "#items-#{apple.id}")

    {:ok, view, _html} = live(conn, ~p"/?kind=link")
    assert has_element?(view, "#items-empty")
  end

  describe "description and tags on a new item" do
    test "saves a note with a description and picked tags", %{conn: conn} do
      {:ok, _} = Items.create_note("Older", ["reading"])
      {:ok, view, _html} = live(conn, ~p"/")

      refute has_element?(view, "#capture-details")
      view |> element("#capture-details-toggle") |> render_click()
      assert has_element?(view, "#capture-details")

      # Tags already in use are offered, so they get reused
      view |> element("#capture-tags-suggest-reading") |> render_click()
      assert has_element?(view, "#capture-tags-tag-reading")

      # A new tag is typed and added with Enter
      view
      |> element("#capture-tags-input")
      |> render_hook("add_tag", %{scope: "capture", tag: "Big Ideas"})

      assert has_element?(view, "#capture-tags-tag-big-ideas")

      view
      |> form("#capture-form",
        capture: %{text: "Plan the trip #travel", description: "Before March", tag_query: "later"}
      )
      |> render_submit()

      item = Enum.find(Items.list_items(), &(&1.title == "Plan the trip"))
      assert item.user_description == "Before March"
      assert item.tags == ["travel", "reading", "big-ideas", "later"]
      assert has_element?(view, "#description-#{item.id}", "Before March")
      refute has_element?(view, "#capture-details")
    end

    test "removing tags and closing the panel throws the details away", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#capture-details-toggle") |> render_click()

      view
      |> element("#capture-tags-input")
      |> render_hook("add_tag", %{scope: "capture", tag: "one"})

      view
      |> element("#capture-tags-input")
      |> render_hook("add_tag", %{scope: "capture", tag: "two"})

      view |> element("#capture-tags-remove-one") |> render_click()
      refute has_element?(view, "#capture-tags-tag-one")

      view
      |> element("#capture-tags-input")
      |> render_hook("remove_last_tag", %{scope: "capture"})

      refute has_element?(view, "#capture-tags-tag-two")

      view
      |> element("#capture-tags-input")
      |> render_hook("add_tag", %{scope: "capture", tag: "three"})

      view |> element("#capture-details-toggle") |> render_click()
      view |> element("#capture-details-toggle") |> render_click()
      refute has_element?(view, "#capture-tags-tag-three")

      view |> element("#capture-details-toggle") |> render_click()
      view |> form("#capture-form", capture: %{text: "Plain note"}) |> render_submit()

      assert [%{tags: [], user_description: nil}] = Items.list_items()
    end

    test "uploaded files get the details too", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#capture-details-toggle") |> render_click()

      view
      |> form("#capture-form", capture: %{description: "Scanned at home"})
      |> render_change()

      view
      |> element("#capture-tags-input")
      |> render_hook("add_tag", %{scope: "capture", tag: "scans"})

      file =
        file_input(view, "#upload-form", :files, [
          %{name: "scan.txt", content: "scanned text", type: "text/plain"}
        ])

      render_upload(file, "scan.txt")

      assert [%{title: "scan.txt", tags: ["scans"], user_description: "Scanned at home"}] =
               Items.list_items()
    end
  end

  describe "editing an item's description and tags" do
    test "changes the description and tags", %{conn: conn} do
      {:ok, _} = Items.create_note("Older", ["ideas"])
      {:ok, note} = Items.create_note("Tag me", ["old"])
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#edit-#{note.id}") |> render_click()
      assert has_element?(view, "#details-form-#{note.id}")
      assert has_element?(view, "#tags-#{note.id}-tag-old")

      # Typing filters the suggestions to matching tags already in use
      view |> form("#details-form-#{note.id}", details: %{tag_query: "ide"}) |> render_change()
      assert has_element?(view, "#tags-#{note.id}-suggest-ideas")
      assert has_element?(view, "#tags-#{note.id}-create", "ide")

      view |> element("#tags-#{note.id}-suggest-ideas") |> render_click()
      view |> element("#tags-#{note.id}-remove-old") |> render_click()

      view
      |> form("#details-form-#{note.id}", details: %{description: "Why I kept this"})
      |> render_submit()

      note = Items.get_item!(note.id)
      assert note.tags == ["ideas"]
      assert note.user_description == "Why I kept this"
      refute has_element?(view, "#details-form-#{note.id}")
      assert has_element?(view, "#description-#{note.id}", "Why I kept this")
      assert has_element?(view, "#tag-ideas")
    end

    test "offers to create a tag no item has yet", %{conn: conn} do
      {:ok, note} = Items.create_note("Tag me")
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#edit-#{note.id}") |> render_click()

      view
      |> form("#details-form-#{note.id}", details: %{tag_query: "Fresh One"})
      |> render_change()

      view |> element("#tags-#{note.id}-create") |> render_click()
      assert has_element?(view, "#tags-#{note.id}-tag-fresh-one")
    end

    test "changes a note's text and keeps its whitespace", %{conn: conn} do
      {:ok, note} = Items.create_note("First\n    second", ["same"])
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#edit-#{note.id}") |> render_click()
      assert has_element?(view, "#body-input-#{note.id}")

      # Unsaved text survives other changes to the form
      text = "  Changed\n\n\t\tthird  \n"
      form = form(view, "#details-form-#{note.id}", details: %{body: text})
      render_change(form)
      view |> element("#tags-#{note.id}-remove-same") |> render_click()
      view |> form("#details-form-#{note.id}") |> render_submit()

      assert %{body: ^text, title: "Changed", tags: []} = Items.get_item!(note.id)
      refute has_element?(view, "#details-form-#{note.id}")
      assert has_element?(view, "#items-#{note.id} h2", "Changed")
    end

    test "keeps the form open when a note's text is emptied", %{conn: conn} do
      {:ok, note} = Items.create_note("Something")
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#edit-#{note.id}") |> render_click()
      view |> form("#details-form-#{note.id}", details: %{body: "  "}) |> render_submit()

      assert has_element?(view, "#flash-error")
      assert has_element?(view, "#details-form-#{note.id}")
      assert Items.get_item!(note.id).body == "Something"
    end

    test "offers no text to edit on a link", %{conn: conn} do
      stub_page(page_html("Page"))
      {:ok, link} = Items.create_link("https://example.com/fixed")
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#edit-#{link.id}") |> render_click()
      assert has_element?(view, "#details-form-#{link.id}")
      refute has_element?(view, "#body-input-#{link.id}")
    end

    test "cancel leaves the item as it was", %{conn: conn} do
      {:ok, note} = Items.create_note("Keep me", ["same"], description: "unchanged")
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#edit-#{note.id}") |> render_click()
      view |> element("#tags-#{note.id}-remove-same") |> render_click()
      view |> element("#cancel-edit-#{note.id}") |> render_click()

      refute has_element?(view, "#details-form-#{note.id}")
      assert %{tags: ["same"], user_description: "unchanged"} = Items.get_item!(note.id)
    end
  end

  describe "paste window" do
    test "saves several lines with their whitespace kept", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      assert has_element?(view, "#paste-button")

      text = "\n    def run do\n\t\tcall()  \n\n\n    end\n# done #ok\n"

      view
      |> form("#paste-form", paste: %{text: text, tags: "Code, big ideas"})
      |> render_submit()

      assert_push_event(view, "clear-input", %{id: "paste-input"})
      assert_push_event(view, "js-exec", %{id: "paste-dialog", attr: "data-close"})

      [item] = Items.list_items()
      assert item.kind == "note"
      assert item.body == text
      assert item.title == "def run do"
      assert item.tags == ["code", "big-ideas"]
      assert has_element?(view, "#items-#{item.id}", "def run do")
    end

    test "keeps the window open when there is nothing to save", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> form("#paste-form", paste: %{text: " \n "}) |> render_submit()

      assert has_element?(view, "#flash-error")
      refute_push_event(view, "js-exec", %{})
      assert Items.list_items() == []
    end
  end

  describe "viewing an item in full" do
    test "shows a note's complete text as it was saved", %{conn: conn} do
      text = String.duplicate("long ", 100) <> "\n\n\n    indented\tline"
      {:ok, item} = Items.create_note(text)
      {:ok, view, _html} = live(conn, ~p"/")

      refute has_element?(view, "#view-dialog")
      view |> element("#view-#{item.id}") |> render_click()

      shown = view |> render() |> LazyHTML.from_fragment() |> LazyHTML.query("#view-body")
      assert LazyHTML.text(shown) == text

      view |> element("#view-dialog") |> render_hook("close_view")
      refute has_element?(view, "#view-dialog")
    end

    test "shows a link's complete address", %{conn: conn} do
      stub_page(page_html("Long link"))
      url = "https://example.com/?q=" <> String.duplicate("abc", 100)
      {:ok, item} = Items.create_link(url)
      {:ok, view, _html} = live(conn, ~p"/")

      view |> element("#view-#{item.id}") |> render_click()
      assert has_element?(view, "#view-url a[href='#{url}']", url)
    end

    test "closes when the item is deleted elsewhere", %{conn: conn} do
      {:ok, item} = Items.create_note("Short lived")
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#view-#{item.id}") |> render_click()
      assert has_element?(view, "#view-dialog")

      {:ok, _} = Items.delete_item(item)
      refute has_element?(view, "#view-dialog")
    end
  end

  test "deletes an item", %{conn: conn} do
    {:ok, note} = Items.create_note("Delete me")
    {:ok, view, _html} = live(conn, ~p"/")

    view |> element("#delete-#{note.id}") |> render_click()

    refute has_element?(view, "#items-#{note.id}")
    assert Items.list_items() == []
  end

  test "updates when another tab saves something", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/")
    {:ok, note} = Items.create_note("From elsewhere")
    assert render(view) =~ "From elsewhere"
    assert has_element?(view, "#items-#{note.id}")
  end

  test "downloads a video from a link", %{conn: conn} do
    stub_page(page_html("Video page"))
    {:ok, link} = Items.create_link("https://example.com/video/9")
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#download-#{link.id}")
    view |> element("#download-#{link.id}") |> render_click()

    assert has_element?(view, "#play-#{link.id}")
    conn = get(conn, ~p"/items/#{link.id}/file")
    assert response(conn, 200) =~ "fake video bytes"
  end

  test "shows why a file's text couldn't be read and retries it", %{conn: conn} do
    {:ok, item} = Items.create_file(tmp_file("x.pdf", "BROKEN"), "x.pdf")
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#error-#{item.id}", "pdftotext failed")
    File.write!(Vault.path(Items.get_item!(item.id).file_path), "readable now")

    view |> element("#retry-#{item.id}") |> render_click()
    refute has_element?(view, "#error-#{item.id}")
    assert Items.get_item!(item.id).body =~ "readable now"
  end

  describe "phone dialog" do
    test "shows a QR code for this computer's address and the same-network note", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      refute has_element?(view, "#phone-dialog")

      view |> element("#phone-button") |> render_click()

      assert has_element?(view, "#phone-dialog")
      assert has_element?(view, "#phone-qr svg")
      assert has_element?(view, "#phone-url", "http://192.168.1.20:#{StashWeb.Network.port()}")
      assert has_element?(view, "#phone-network-note", "same network")
      assert has_element?(view, "#access-key-value[value='#{Stash.AccessKey.get()}']")

      view |> element("#phone-dialog-close") |> render_click()
      refute has_element?(view, "#phone-dialog")
    end

    test "switches to another address", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#phone-button") |> render_click()

      view |> element("#phone-addresses button", "10.0.0.5") |> render_click()
      assert has_element?(view, "#phone-url", "http://10.0.0.5:#{StashWeb.Network.port()}")
    end

    test "explains why a phone can't connect instead of showing a code", %{conn: conn} do
      previous = Application.get_env(:stash, StashWeb.Network)
      Application.put_env(:stash, StashWeb.Network, Keyword.put(previous, :wsl_nat, true))
      on_exit(fn -> Application.put_env(:stash, StashWeb.Network, previous) end)

      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#phone-button") |> render_click()

      assert has_element?(view, "#phone-problem", "WSL")
      refute has_element?(view, "#phone-qr")
      assert has_element?(view, "#phone-network-note")
    end

    test "makes a new access key", %{conn: conn} do
      old = Stash.AccessKey.get()
      {:ok, view, _html} = live(conn, ~p"/")
      view |> element("#phone-button") |> render_click()

      view |> element("#reset-access-key") |> render_click()

      new = Stash.AccessKey.get()
      assert new != old
      assert has_element?(view, "#access-key-value[value='#{new}']")
    end
  end
end
