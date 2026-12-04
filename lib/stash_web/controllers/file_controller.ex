defmodule StashWeb.FileController do
  use StashWeb, :controller

  alias Stash.{Items, Vault}
  alias Stash.Items.Item

  # Types the browser may show directly. Anything else (HTML, SVG, scripts…)
  # is downloaded so it can never run inside the app's own origin.
  @inline_prefixes ["image/", "video/", "audio/"]
  @inline_types ["application/pdf", "text/plain"]
  @never_inline ["image/svg+xml"]

  def show(conn, %{"id" => id}) do
    case Items.get_item!(id) do
      # Saved files, and links whose video/audio was downloaded
      %Item{file_path: relative} = item when is_binary(relative) ->
        path = Vault.path(relative)

        if File.regular?(path) do
          send_download(conn, {:file, path},
            filename: item.original_filename,
            content_type: item.mime_type || "application/octet-stream",
            disposition: disposition(item.mime_type)
          )
        else
          send_resp(conn, 404, "File is missing from the vault")
        end

      _ ->
        send_resp(conn, 404, "No saved file for this item")
    end
  end

  defp disposition(mime) when mime in @never_inline, do: :attachment
  defp disposition(mime) when mime in @inline_types, do: :inline

  defp disposition(mime) when is_binary(mime) do
    if String.starts_with?(mime, @inline_prefixes), do: :inline, else: :attachment
  end

  defp disposition(_), do: :attachment
end
