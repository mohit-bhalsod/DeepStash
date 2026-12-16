defmodule StashWeb.Api.ItemControllerTest do
  use StashWeb.ConnCase

  import Stash.Fixtures

  alias Stash.{AccessKey, Items, Vault}

  setup %{conn: conn} do
    on_exit(fn -> File.rm_rf(Vault.dir()) end)

    authed =
      conn
      |> put_req_header("authorization", "Bearer " <> AccessKey.get())
      |> put_req_header("accept", "application/json")

    {:ok, authed: authed}
  end

  test "needs the access key, even from this computer", %{conn: conn} do
    conn = post(conn, ~p"/api/items", %{text: "hello"})
    assert json_response(conn, 401)["error"] =~ "access key"

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer nope")
      |> post(~p"/api/items", %{text: "hello"})

    assert json_response(conn, 401)
    assert Items.list_items() == []
  end

  test "ping checks the key without saving anything", %{conn: conn, authed: authed} do
    assert authed |> get(~p"/api/ping") |> json_response(200) == %{"ok" => true, "app" => "stash"}
    assert conn |> get(~p"/api/ping") |> json_response(401)
  end

  test "saves a link with the title the browser knows", %{authed: conn} do
    # A page without its own title keeps the one sent along
    stub_page("<html><body>No title here</body></html>")

    conn =
      post(conn, ~p"/api/items", %{
        url: "https://example.com/app",
        title: "Dashboard – Example",
        tags: "work, Reading List"
      })

    assert %{"item" => %{"id" => id, "kind" => "link"}} = json_response(conn, 201)
    item = Items.get_item!(id)
    assert item.title == "Dashboard – Example"
    assert item.tags == ["work", "reading-list"]
    assert item.status == "ready"
  end

  test "saves a description sent along", %{authed: conn} do
    note =
      conn
      |> post(~p"/api/items", %{text: "Call mum", description: "about Sunday lunch"})
      |> json_response(201)

    assert %{"description" => "about Sunday lunch"} = note["item"]
    assert Items.get_item!(note["item"]["id"]).user_description == "about Sunday lunch"
  end

  test "the page's own title wins over the one sent along", %{authed: conn} do
    stub_page(page_html("Real Title"))
    conn = post(conn, ~p"/api/items", %{url: "https://example.com/x", title: "Tab title"})
    assert %{"item" => %{"id" => id}} = json_response(conn, 201)
    assert Items.get_item!(id).title == "Real Title"
  end

  test "text becomes a note, or a link when it is one", %{authed: conn} do
    stub_page(page_html("Example"))

    note = conn |> post(~p"/api/items", %{text: "Call mum #family"}) |> json_response(201)
    assert %{"kind" => "note", "tags" => ["family"]} = note["item"]

    link = conn |> post(~p"/api/items", %{text: "example.com"}) |> json_response(201)
    assert %{"kind" => "link", "url" => "https://example.com"} = link["item"]
  end

  test "reports duplicates with the item already saved", %{authed: conn} do
    stub_page(page_html("Example"))
    first = conn |> post(~p"/api/items", %{url: "https://example.com"}) |> json_response(201)
    again = conn |> post(~p"/api/items", %{url: "https://example.com"}) |> json_response(200)

    assert again["duplicate"] == true
    assert again["item"]["id"] == first["item"]["id"]
  end

  test "saves an uploaded file", %{authed: conn} do
    upload = %Plug.Upload{
      path: tmp_file("plan.txt", "quarterly plan"),
      filename: "plan.txt",
      content_type: "text/plain"
    }

    conn = post(conn, ~p"/api/items", %{file: upload, tags: "work"})

    assert %{"item" => %{"id" => id, "kind" => "file", "title" => "plan.txt"}} =
             json_response(conn, 201)

    assert Items.get_item!(id).body == "quarterly plan"
  end

  test "rejects requests with nothing to save", %{authed: conn} do
    assert conn |> post(~p"/api/items", %{}) |> json_response(422)
    assert conn |> post(~p"/api/items", %{text: "  "}) |> json_response(422)
  end
end
