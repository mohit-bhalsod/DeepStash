defmodule StashWeb.Plugs.RequireAccess do
  @moduledoc """
  Keeps the web app private to this computer and to devices that scanned
  its QR code.

  * Requests from this computer (loopback) always pass.
  * `?key=<access key>` signs the device in: the session remembers it and
    the key is removed from the address bar.
  * Anything else gets a page explaining how to connect.
  """
  import Bitwise
  import Plug.Conn

  alias Stash.AccessKey

  def init(opts), do: opts

  def call(conn, _opts) do
    cond do
      local?(conn) ->
        conn

      AccessKey.valid?(conn.query_params["key"]) ->
        conn
        |> configure_session(renew: true)
        |> put_session(:access, AccessKey.fingerprint())
        |> Phoenix.Controller.redirect(to: without_key(conn))
        |> halt()

      get_session(conn, :access) == AccessKey.fingerprint() ->
        conn

      true ->
        conn
        |> put_status(:forbidden)
        |> Phoenix.Controller.html(forbidden_page())
        |> halt()
    end
  end

  @doc "Whether a request comes from this computer."
  def local?(%Plug.Conn{remote_ip: ip}), do: loopback?(ip)

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  # IPv4-mapped 127.x.x.x
  defp loopback?({0, 0, 0, 0, 0, 0xFFFF, hi, _lo}) when hi >>> 8 == 127, do: true
  defp loopback?(_), do: false

  defp without_key(conn) do
    query = conn.query_params |> Map.delete("key") |> Plug.Conn.Query.encode()
    if query == "", do: conn.request_path, else: conn.request_path <> "?" <> query
  end

  defp forbidden_page do
    """
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>Stash is private</title>
        <style>
          body { margin: 0; min-height: 100vh; display: grid; place-items: center;
                 font: 16px/1.5 system-ui, sans-serif; background: #f6f6f4; color: #1f1f1f; }
          main { max-width: 26rem; padding: 2rem; }
          h1 { font-size: 1.25rem; margin: 0 0 .5rem; }
          p { margin: 0 0 .75rem; color: #555; }
          @media (prefers-color-scheme: dark) {
            body { background: #18181b; color: #f4f4f5; } p { color: #a1a1aa; }
          }
        </style>
      </head>
      <body>
        <main>
          <h1>This Stash is private</h1>
          <p>To use it on this device, open Stash on the computer it runs on, click the
             QR-code icon at the top, and scan the code.</p>
        </main>
      </body>
    </html>
    """
  end
end
