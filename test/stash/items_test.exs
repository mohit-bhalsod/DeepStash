defmodule Stash.ItemsTest do
  use Stash.DataCase

  import Stash.Fixtures

  alias Stash.{Items, Vault}

  setup do
    on_exit(fn -> File.rm_rf(Vault.dir()) end)
    :ok
  end

  describe "notes" do
    test "uses the first line as the title and normalizes tags" do
      {:ok, item} = Items.create_note("  Groceries\nmilk and eggs ", ["#Home", "To Do", "home"])

      assert item.kind == "note"
      assert item.title == "Groceries"
      assert item.body == "Groceries\nmilk and eggs"
      assert item.tags == ["home", "to-do"]
    end

    test "keeps the description written for it" do
      {:ok, item} = Items.create_note("Groceries", [], description: "  for Sunday  ")
      assert item.user_description == "for Sunday"

      {:ok, item} = Items.create_note("Bills", [], description: "   ")
      assert item.user_description == nil
    end

    test "requires text" do
      assert {:error, changeset} = Items.create_note("   ")
      assert %{body: ["can't be blank"]} = errors_on(changeset)
    end
  end

  describe "links" do
    test "fetches title, description and page text" do
      stub_page(page_html("Elixir Lang", "Dynamic and functional", "Pattern matching everywhere"))

      {:ok, item} = Items.create_link("example.com/elixir", ["lang"])
      assert item.url == "https://example.com/elixir"

      item = Items.get_item!(item.id)
      assert item.status == "ready"
      assert item.title == "Elixir Lang"
      assert item.description == "Dynamic and functional"
      assert item.site_name == "Example Site"
      assert item.image_url == "https://example.com/cover.png"
      assert item.body =~ "Pattern matching everywhere"
      refute item.body =~ "hidden"
      assert item.tags == ["lang"]
    end

    test "fetching the page never replaces the description written for it" do
      stub_page(page_html("Elixir Lang", "The page's own description"))

      {:ok, item} = Items.create_link("example.com/elixir", [], description: "Read this weekend")

      item = Items.get_item!(item.id)
      assert item.status == "ready"
      assert item.description == "The page's own description"
      assert item.user_description == "Read this weekend"
    end

    test "refuses the same URL twice" do
      stub_page(page_html("Once"))
      {:ok, first} = Items.create_link("https://example.com/a")
      assert {:error, {:duplicate, dup}} = Items.create_link(" https://example.com/a ")
      assert dup.id == first.id
    end

    test "marks the link as failed when the page can't be fetched" do
      stub_page({404, "text/html", "gone"})
      {:ok, item} = Items.create_link("https://example.com/missing")

      item = Items.get_item!(item.id)
      assert item.status == "failed"
      assert item.error == "HTTP 404"
      assert item.title == "https://example.com/missing"
    end

    test "uses the filename for links to non-HTML files" do
      stub_page({200, "application/pdf", "%PDF-1.7"})
      {:ok, item} = Items.create_link("https://example.com/docs/My%20Paper.pdf")

      item = Items.get_item!(item.id)
      assert item.title == "My Paper.pdf"
      assert item.mime_type == "application/pdf"
    end

    test "rejects URLs that are not http(s)" do
      assert {:error, changeset} = Items.create_link("ftp://example.com/file")
      assert %{url: ["must be an http(s) URL"]} = errors_on(changeset)
    end
  end

  describe "files" do
    test "copies the file into the vault and indexes text files" do
      source = tmp_file("Meeting notes.txt", "Quarterly roadmap discussion")

      {:ok, item} = Items.create_file(source, "Meeting notes.txt", "text/plain", ["work"])

      assert item.kind == "file"
      assert item.size == byte_size("Quarterly roadmap discussion")
      assert item.file_path =~ ~r"^files/\d{4}/\d{2}/[0-9a-f]{12}-Meeting notes\.txt$"
      assert File.read!(Vault.path(item.file_path)) == "Quarterly roadmap discussion"
      assert item.body == "Quarterly roadmap discussion"
      assert [%{id: id}] = Items.list_items(q: "roadmap")
      assert id == item.id
    end

    test "detects the type from the name when the browser doesn't send one" do
      {:ok, item} = Items.create_file(tmp_file("a.png", "fake png"), "a.png", "")
      assert item.mime_type == "image/png"
    end

    test "refuses a file with the same contents" do
      {:ok, first} = Items.create_file(tmp_file("a.bin", "same"), "a.bin")
      assert {:error, {:duplicate, dup}} = Items.create_file(tmp_file("b.bin", "same"), "b.bin")
      assert dup.id == first.id
    end

    test "deleting the item removes the stored copy" do
      {:ok, item} = Items.create_file(tmp_file("x.txt", "bye"), "x.txt")
      path = Vault.path(item.file_path)
      assert File.exists?(path)

      {:ok, _} = Items.delete_item(item)
      refute File.exists?(path)
      assert Items.list_items() == []
    end
  end

  describe "listing and search" do
    setup do
      stub_page(page_html("Phoenix LiveView guide", "Real-time UIs", "Streams and uploads"))
      {:ok, link} = Items.create_link("https://example.com/liveview", ["elixir"])
      {:ok, note} = Items.create_note("Buy coffee beans\nethiopian roast", ["home"])

      {:ok, file} =
        Items.create_file(tmp_file("todo.txt", "renew passport"), "todo.txt", nil, ["home"])

      %{link: link, note: note, file_item: file}
    end

    test "lists newest first", %{link: link, note: note, file_item: file} do
      assert Enum.map(Items.list_items(), & &1.id) == [file.id, note.id, link.id]
    end

    test "searches all text with prefix matching and highlights matches", %{link: link} do
      assert [item] = Items.list_items(q: "upl")
      assert item.id == link.id
      assert item.snippet =~ "\x01uploads\x02"
    end

    test "every word must match" do
      assert [_] = Items.list_items(q: "coffee roast")
      assert [] = Items.list_items(q: "coffee passport")
    end

    test "ignores characters that would break the search syntax" do
      # Quotes, operators and lone punctuation are treated as plain text, not syntax
      assert [_] = Items.list_items(q: ~s(coffee" -* "roast))
      assert [] = Items.list_items(q: "coffee OR passport")
      assert length(Items.list_items(q: "  -  ")) == 3
    end

    test "filters by kind and tag", %{note: note, file_item: file} do
      assert [%{id: id}] = Items.list_items(kind: "note")
      assert id == note.id

      assert Enum.map(Items.list_items(tag: "home"), & &1.id) == [file.id, note.id]
      assert [%{id: ^id}] = Items.list_items(tag: "home", kind: "note")
    end

    test "counts kinds and tags" do
      assert Items.count_by_kind() == %{"link" => 1, "note" => 1, "file" => 1}
      assert Items.list_tags() == [{"home", 2}, {"elixir", 1}]
    end

    test "search reflects edited tags", %{note: note} do
      {:ok, _} = Items.update_tags(note, "Groceries, home")
      assert [%{id: id}] = Items.list_items(q: "groceries")
      assert id == note.id
    end
  end

  describe "update_details/2" do
    test "changes the description and tags, reusing tags other items have" do
      {:ok, other} = Items.create_note("Other", ["reading"])
      {:ok, note} = Items.create_note("Some note", ["old"], description: "first")

      {:ok, note} =
        Items.update_details(note, %{description: "  second  ", tags: "Reading, Later"})

      assert note.user_description == "second"
      assert note.tags == ["reading", "later"]

      assert Enum.map(Items.list_items(tag: "reading"), & &1.id) |> Enum.sort() ==
               Enum.sort([other.id, note.id])

      assert {"reading", 2} in Items.list_tags()
    end

    test "keeps what is left out and removes an emptied description" do
      {:ok, note} = Items.create_note("Some note", ["keep"], description: "first")

      {:ok, note} = Items.update_details(note, %{"description" => ""})
      assert note.user_description == nil
      assert note.tags == ["keep"]
    end

    test "limits the description's length" do
      {:ok, note} = Items.create_note("Some note")
      too_long = String.duplicate("a", Stash.Items.Item.max_description() + 1)

      assert {:error, changeset} = Items.update_details(note, %{description: too_long})
      assert %{user_description: [_]} = errors_on(changeset)
    end

    test "changes a note's text as given, with its title and search" do
      {:ok, note} = Items.create_note("Old title\nold words", ["keep"])
      {:ok, note} = Items.update_details(note, %{"body" => "\r\n  New title\r\n\tquokka \r\n"})

      assert note.body == "\n  New title\n\tquokka \n"
      assert note.title == "New title"
      assert note.tags == ["keep"]
      assert [_] = Items.list_items(q: "quokka")
      assert [] = Items.list_items(q: "old words")

      assert {:error, changeset} = Items.update_details(note, %{body: " \n "})
      assert %{body: [_]} = errors_on(changeset)
    end

    test "never changes the text of links" do
      stub_page(page_html("Page"))
      {:ok, link} = Items.create_link("https://example.com/fixed")
      link = Items.get_item!(link.id)

      {:ok, updated} = Items.update_details(link, %{body: "other"})
      assert {updated.body, updated.title} == {link.body, link.title}
    end

    test "makes the description searchable" do
      {:ok, note} = Items.create_note("Plain title")
      {:ok, _} = Items.update_details(note, %{description: "remember the quokka"})

      assert [%{id: id}] = Items.list_items(q: "quokka")
      assert id == note.id
    end
  end

  test "fts_query quotes every word and drops punctuation-only words" do
    assert Items.fts_query(~s(foo "bar baz)) == ~s("foo"* "bar"* "baz"*)
    assert Items.fts_query(" - * ") == nil
    assert Items.fts_query(nil) == nil
  end

  test "safe_name keeps names readable and portable" do
    assert Vault.safe_name("../../etc/passwd") == "passwd"
    assert Vault.safe_name("Report: Q1/Q2 <final>?.pdf") == "Q2 _final_.pdf"
    assert Vault.safe_name("résumé.pdf") == "résumé.pdf"
    assert Vault.safe_name("...") == "file"
  end
end
