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

  test "edits tags", %{conn: conn} do
    {:ok, note} = Items.create_note("Tag me")
    {:ok, view, _html} = live(conn, ~p"/")

    view |> element("#edit-tags-#{note.id}") |> render_click()

    view
    |> form("#tags-form-#{note.id}", tags: %{tags: "Ideas, later"})
    |> render_submit()

    assert Items.get_item!(note.id).tags == ["ideas", "later"]
    assert has_element?(view, "#tag-ideas")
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
