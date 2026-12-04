defmodule Stash.Extract do
  @moduledoc """
  Reads the text out of saved files so they can be searched.

    * PDFs        - `pdftotext` (poppler-utils), or Tika when configured
    * Images      - OCR with `tesseract`
    * Office etc. - an Apache Tika server, when `TIKA_URL` is set
    * Plain text  - read directly when the file is saved (see `Stash.Items`)
  """

  alias Stash.{Tools, Vault}
  alias Stash.Items.Item

  # Text kept for search, in bytes.
  @max_bytes 2_000_000

  @ocr_types ~w(image/png image/jpeg image/webp image/tiff image/bmp image/gif)

  # Formats only Tika can read. Not exhaustive, just the common ones.
  @tika_types ~w(
    application/msword
    application/vnd.openxmlformats-officedocument.wordprocessingml.document
    application/vnd.ms-excel
    application/vnd.openxmlformats-officedocument.spreadsheetml.sheet
    application/vnd.ms-powerpoint
    application/vnd.openxmlformats-officedocument.presentationml.presentation
    application/vnd.oasis.opendocument.text
    application/vnd.oasis.opendocument.spreadsheet
    application/vnd.oasis.opendocument.presentation
    application/rtf
    application/epub+zip
    message/rfc822
  )

  @doc "Whether text can be extracted from files of this type."
  def extractable?("application/pdf"), do: true
  def extractable?(mime) when mime in @ocr_types, do: true
  def extractable?(mime) when mime in @tika_types, do: true
  def extractable?(_), do: false

  @doc """
  Extracts the text of a saved file. Returns `{:ok, text}` (text may be nil
  when the file has none) or `{:error, reason}`.
  """
  def extract(%Item{file_path: relative, mime_type: mime}) when is_binary(relative) do
    path = Vault.path(relative)

    result =
      cond do
        not File.regular?(path) -> {:error, "the file is missing from the vault"}
        mime == "application/pdf" -> pdf(path)
        mime in @ocr_types -> ocr(path)
        mime in @tika_types -> tika(path, mime)
        true -> {:ok, nil}
      end

    with {:ok, text} <- result, do: {:ok, clean(text)}
  end

  def extract(_item), do: {:ok, nil}

  defp pdf(path) do
    case Tools.run(:pdftotext, ["-enc", "UTF-8", "-q", path, "-"]) do
      {:ok, text} ->
        {:ok, text}

      {:error, reason} ->
        # Fall back to Tika when pdftotext isn't available
        if tika_url(),
          do: tika(path, "application/pdf"),
          else: {:error, reason <> pdf_hint(reason)}
    end
  end

  defp pdf_hint(reason) do
    if reason =~ "not installed", do: " (install poppler-utils)", else: ""
  end

  defp ocr(path) do
    languages =
      :stash |> Application.get_env(__MODULE__, []) |> Keyword.get(:ocr_languages, "eng")

    Tools.run(:tesseract, [path, "stdout", "-l", languages], timeout: 300_000)
  end

  defp tika(path, mime) do
    case tika_url() do
      nil ->
        {:error, "reading this file type needs an Apache Tika server (set TIKA_URL)"}

      url ->
        options =
          Keyword.merge(
            [
              url: String.trim_trailing(url, "/") <> "/tika",
              body: File.stream!(path, 65_536),
              headers: [accept: "text/plain; charset=UTF-8", content_type: mime],
              receive_timeout: 300_000,
              decode_body: false
            ],
            config(:req_options, [])
          )

        case Req.put(options) do
          {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
          {:ok, %Req.Response{status: status}} -> {:error, "Tika answered HTTP #{status}"}
          {:error, exception} -> {:error, "Tika unreachable: #{Exception.message(exception)}"}
        end
    end
  end

  defp tika_url, do: config(:tika_url, nil)

  defp clean(nil), do: nil

  defp clean(text) do
    text =
      text
      |> String.replace_invalid()
      |> String.replace(~r/[ \t\f\r]+/u, " ")
      |> String.replace(~r/\n\s*\n\s*\n+/u, "\n\n")
      |> String.trim()

    text = if byte_size(text) > @max_bytes, do: truncate(text), else: text
    if text == "", do: nil, else: text
  end

  # Cut at a character boundary.
  defp truncate(text) do
    text |> binary_part(0, @max_bytes) |> String.replace_invalid("")
  end

  defp config(key, default) do
    :stash |> Application.get_env(__MODULE__, []) |> Keyword.get(key, default)
  end
end
