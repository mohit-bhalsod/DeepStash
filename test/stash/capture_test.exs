defmodule Stash.CaptureTest do
  use Stash.DataCase

  import Stash.Fixtures

  alias Stash.Capture

  test "url? recognizes bare domains but not filenames" do
    assert Capture.url?("https://example.com/a b") == false
    assert Capture.url?("https://example.com/a")
    assert Capture.url?("www.example.com")
    assert Capture.url?("news.ycombinator.com")
    assert Capture.url?("example.co.uk/path?x=1")
    refute Capture.url?("notes.txt")
    refute Capture.url?("report.final.pdf")
    refute Capture.url?("just a sentence.")
  end

  test "parse splits trailing tags only" do
    assert Capture.parse("https://x.com #a #b") == {"https://x.com", ["#a", "#b"]}
    assert Capture.parse("use C# daily") == {"use C# daily", []}
    assert Capture.parse("#solo") == {"", ["#solo"]}
    assert Capture.parse("line one\nline #two") == {"line one\nline", ["#two"]}
  end

  test "save makes a link or a note and merges extra tags" do
    stub_page(page_html("Example"))

    assert {:ok, link} = Capture.save("example.com #read", "From Phone")
    assert link.kind == "link"
    assert link.tags == ["read", "from-phone"]

    assert {:ok, note} = Capture.save("Buy milk #home", ["errands"])
    assert note.kind == "note"
    assert note.tags == ["home", "errands"]

    assert {:error, :empty} = Capture.save("   ")
  end
end
