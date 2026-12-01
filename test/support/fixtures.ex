defmodule Stash.Fixtures do
  @moduledoc "Helpers shared by tests."

  @doc "Makes every link fetch return `html` (or `{status, content_type, body}`)."
  def stub_page(html) when is_binary(html), do: stub_page({200, "text/html", html})

  def stub_page({status, content_type, body}) do
    Req.Test.stub(Stash.Links, fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type(content_type)
      |> Plug.Conn.send_resp(status, body)
    end)
  end

  def page_html(title, description \\ "A description", text \\ "Body text") do
    """
    <html>
      <head>
        <title>#{title}</title>
        <meta name="description" content="#{description}">
        <meta property="og:site_name" content="Example Site">
        <meta property="og:image" content="/cover.png">
      </head>
      <body><script>var hidden = 1;</script><p>#{text}</p></body>
    </html>
    """
  end

  @doc "Writes `content` to a temporary file and returns its path."
  def tmp_file(name, content) do
    dir = Path.join(System.tmp_dir!(), "stash-test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    path = Path.join(dir, name)
    File.write!(path, content)
    path
  end
end
