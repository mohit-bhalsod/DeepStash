defmodule Stash.ExtractionTest do
  use Stash.DataCase

  import Stash.Fixtures

  alias Stash.{Items, Vault}
  alias Stash.Items.Item

  setup do
    on_exit(fn -> File.rm_rf(Vault.dir()) end)
    :ok
  end

  describe "text extraction" do
    test "reads text out of PDFs" do
      {:ok, item} =
        Items.create_file(tmp_file("report.pdf", "Quarterly revenue grew"), "report.pdf")

      item = Items.get_item!(item.id)
      assert item.status == "ready"
      assert item.body =~ "Quarterly revenue grew"
      assert [%{id: id}] = Items.list_items(q: "revenue")
      assert id == item.id
    end

    test "reads text in images" do
      {:ok, item} = Items.create_file(tmp_file("receipt.png", "Total 42 euros"), "receipt.png")

      item = Items.get_item!(item.id)
      assert item.status == "ready"
      assert item.body =~ "Total 42 euros"
    end

    test "marks the file as failed when the tool fails, and can retry" do
      {:ok, item} = Items.create_file(tmp_file("bad.pdf", "BROKEN"), "bad.pdf")

      item = Items.get_item!(item.id)
      assert item.status == "failed"
      assert item.error =~ "pdftotext failed"

      File.write!(Vault.path(item.file_path), "fixed now")
      {:ok, _} = Items.retry(item)
      assert %Item{status: "ready", body: body} = Items.get_item!(item.id)
      assert body =~ "fixed now"
    end

    test "explains when pdftotext is missing" do
      with_config(Stash.Tools, paths: [pdftotext: "/nonexistent/pdftotext"])

      {:ok, item} = Items.create_file(tmp_file("a.pdf", "text"), "a.pdf")
      item = Items.get_item!(item.id)
      assert item.status == "failed"
      assert item.error == "pdftotext is not installed (install poppler-utils)"
    end

    test "Office files need Tika" do
      {:ok, item} = Items.create_file(tmp_file("plan.docx", "binary"), "plan.docx")

      item = Items.get_item!(item.id)
      assert item.status == "failed"
      assert item.error =~ "Apache Tika"
    end

    test "Office files are read through Tika when it is configured" do
      with_config(Stash.Extract,
        tika_url: "http://tika.test:9998",
        req_options: [plug: {Req.Test, Stash.Extract}, retry: false]
      )

      Req.Test.stub(Stash.Extract, fn conn ->
        assert conn.method == "PUT"
        assert conn.request_path == "/tika"
        Plug.Conn.send_resp(conn, 200, "Roadmap for next year")
      end)

      {:ok, item} = Items.create_file(tmp_file("plan.docx", "binary"), "plan.docx")

      assert %Item{status: "ready", body: "Roadmap for next year"} = Items.get_item!(item.id)
    end

    test "other files are not processed" do
      {:ok, item} = Items.create_file(tmp_file("archive.zip", "zip"), "archive.zip")
      assert %Item{status: "ready", body: nil} = Items.get_item!(item.id)
    end
  end

  describe "video links" do
    setup do
      stub_page(page_html("Some page"))
      :ok
    end

    test "are detected and offer a download" do
      {:ok, item} = Items.create_link("https://example.com/video/1")

      item = Items.get_item!(item.id)
      assert item.media_status == "available"
      assert item.media["kind"] == "video"
      assert item.media["duration"] == 125
      assert item.media["uploader"] == "Test Channel"
      # yt-dlp's description replaces the page's
      assert item.description == "The description from the video itself"
    end

    test "other links are recorded as checked" do
      {:ok, item} = Items.create_link("https://example.com/article")

      item = Items.get_item!(item.id)
      assert item.media == %{}
      assert item.media_status == nil
      assert {:error, :not_downloadable} = Items.download_media(item)
    end

    test "download into the vault with progress updates" do
      {:ok, item} = Items.create_link("https://example.com/video/2")
      Items.subscribe()

      {:ok, _} = item.id |> Items.get_item!() |> Items.download_media()

      item = Items.get_item!(item.id)
      assert item.media_status == "downloaded"
      assert item.mime_type == "video/mp4"
      assert item.original_filename == "A Test Video.mp4"
      assert File.read!(Vault.path(item.file_path)) =~ "fake video bytes"

      id = item.id
      assert_received {:media_progress, ^id, 10}
      assert_received {:media_progress, ^id, 55}
      assert_received {:media_progress, ^id, 100}

      {:ok, _} = Items.delete_item(item)
      refute File.exists?(Vault.path(item.file_path))
    end

    test "failed downloads keep yt-dlp's reason" do
      {:ok, item} = Items.create_link("https://example.com/video/broken")
      {:ok, _} = item.id |> Items.get_item!() |> Items.download_media()

      item = Items.get_item!(item.id)
      assert item.media_status == "failed"
      assert item.media_error == "Video unavailable"
      assert item.file_path == nil
    end
  end

  describe "backfill" do
    test "queues work for items saved before it existed" do
      stub_page(page_html("Old link"))
      {:ok, link} = Items.create_link("https://example.com/video/old")
      {:ok, pdf} = Items.create_file(tmp_file("old.pdf", "legacy text"), "old.pdf")

      # Pretend these were saved by milestone 1
      Repo.update_all(Item, set: [media: nil, media_status: nil])
      Repo.update_all(from(i in Item, where: i.id == ^pdf.id), set: [body: nil, status: "ready"])
      Repo.update_all(from(i in Item, where: i.id == ^link.id), set: [media_status: nil])

      :ok = Items.backfill()

      assert Items.get_item!(link.id).media_status == "available"
      assert Items.get_item!(pdf.id).body =~ "legacy text"
    end

    test "marks downloads cut off by a restart as failed" do
      stub_page(page_html("Video"))
      {:ok, link} = Items.create_link("https://example.com/video/3")
      Repo.update_all(Item, set: [media_status: "downloading"])

      :ok = Items.backfill()

      assert %Item{media_status: "failed", media_error: "Interrupted. Try again."} =
               Items.get_item!(link.id)
    end
  end

  test "summarize ignores playlists and pages without media" do
    assert Stash.Media.summarize(%{"_type" => "playlist"}) == :none

    assert Stash.Media.summarize(%{"formats" => [%{"vcodec" => "none", "acodec" => "none"}]}) ==
             :none

    assert {:ok, %{"kind" => "audio"}} =
             Stash.Media.summarize(%{"formats" => [%{"vcodec" => "none", "acodec" => "opus"}]})
  end

  # Temporarily merges `opts` into an app config key for one test.
  defp with_config(key, opts) do
    original = Application.get_env(:stash, key, [])
    Application.put_env(:stash, key, Keyword.merge(original, opts))
    on_exit(fn -> Application.put_env(:stash, key, original) end)
  end
end
