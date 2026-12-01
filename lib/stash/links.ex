defmodule Stash.Links do
  @moduledoc """
  Fetches a saved link and fills in its title, description and page text.
  """
  require Logger

  alias Stash.Items
  alias Stash.Items.Item

  # Page text kept for search, in characters.
  @max_text 200_000

  @doc """
  Fetches metadata for a link in the background (inline when configured with
  `async: false`, as in tests). The result is broadcast like any other update.
  """
  def enrich_later(%Item{} = item) do
    if config(:async, true) do
      Task.Supervisor.start_child(Stash.TaskSupervisor, fn -> enrich(item) end)
      :ok
    else
      enrich(item)
      :ok
    end
  end

  @doc "Fetches metadata for a link now and stores it on the item."
  def enrich(%Item{url: url} = item) do
    case fetch_metadata(url) do
      {:ok, meta} ->
        Items.update_metadata(item, Map.merge(meta, %{status: "ready", error: nil}))

      {:error, reason} ->
        Logger.info("Could not fetch #{url}: #{reason}")
        Items.update_metadata(item, %{status: "failed", error: reason})
    end
  end

  @doc "Downloads `url` and returns what could be learned about it."
  def fetch_metadata(url) do
    options =
      Keyword.merge(
        [
          headers: [
            user_agent: "Mozilla/5.0 (compatible; Stash/0.1; personal bookmark manager)",
            accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.8"
          ],
          receive_timeout: 15_000,
          max_redirects: 5,
          decode_body: false
        ],
        config(:req_options, [])
      )

    case Req.get(url, options) do
      {:ok, %Req.Response{status: status} = resp} when status in 200..299 ->
        {:ok, parse(resp, url)}

      {:ok, %Req.Response{status: status}} ->
        {:error, "HTTP #{status}"}

      {:error, exception} ->
        {:error, Exception.message(exception)}
    end
  end

  defp parse(resp, url) do
    content_type = resp |> Req.Response.get_header("content-type") |> List.first("")
    mime = content_type |> String.split(";") |> hd() |> String.trim() |> String.downcase()

    if mime in ["text/html", "application/xhtml+xml", ""] do
      resp.body |> to_utf8() |> parse_html(url)
    else
      %{title: filename_from_url(url), mime_type: mime}
    end
  end

  @doc false
  def parse_html(html, url) do
    case Floki.parse_document(html) do
      {:ok, doc} ->
        title =
          meta(doc, "property", "og:title") || meta(doc, "name", "twitter:title") ||
            doc |> Floki.find("title") |> Floki.text() |> clean()

        %{
          title: blank_to_nil(title) || url,
          description:
            meta(doc, "property", "og:description") || meta(doc, "name", "description"),
          site_name: meta(doc, "property", "og:site_name"),
          image_url: doc |> meta("property", "og:image") |> absolute(url),
          body: page_text(doc),
          mime_type: "text/html"
        }

      {:error, _} ->
        %{title: url}
    end
  end

  defp meta(doc, attr, name) do
    doc
    |> Floki.find(~s(meta[#{attr}="#{name}"]))
    |> Floki.attribute("content")
    |> List.first()
    |> clean()
    |> blank_to_nil()
  end

  defp page_text(doc) do
    doc
    |> Floki.filter_out("script")
    |> Floki.filter_out("style")
    |> Floki.filter_out("noscript")
    |> Floki.filter_out("svg")
    |> Floki.filter_out("template")
    |> Floki.find("body")
    |> Floki.text(sep: " ")
    |> clean()
    |> String.slice(0, @max_text)
    |> blank_to_nil()
  end

  defp clean(nil), do: nil
  defp clean(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: text

  defp absolute(nil, _base), do: nil
  defp absolute(path, base), do: base |> URI.merge(path) |> URI.to_string()

  defp filename_from_url(url) do
    case URI.parse(url) do
      %URI{path: path} when is_binary(path) and path not in ["", "/"] ->
        path |> Path.basename() |> URI.decode()

      _ ->
        url
    end
  end

  # Pages that are not UTF-8 are almost always Latin-1 / Windows-1252.
  defp to_utf8(body) when is_binary(body) do
    if String.valid?(body) do
      body
    else
      case :unicode.characters_to_binary(body, :latin1) do
        text when is_binary(text) -> text
        _ -> ""
      end
    end
  end

  defp to_utf8(_), do: ""

  defp config(key, default) do
    :stash |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
