defmodule StashWeb.Plugs.RequireApiKey do
  @moduledoc """
  API requests must carry the access key as `Authorization: Bearer <key>`,
  even from this computer: otherwise any web page open in a browser here
  could post to Stash on localhost.
  """
  import Plug.Conn

  alias Stash.AccessKey

  def init(opts), do: opts

  def call(conn, _opts) do
    with ["Bearer " <> key] <- get_req_header(conn, "authorization"),
         true <- AccessKey.valid?(String.trim(key)) do
      conn
    else
      _ ->
        conn
        |> put_status(:unauthorized)
        |> Phoenix.Controller.json(%{
          error:
            "Missing or wrong access key. Find it in Stash under the QR-code icon, " <>
              "then send it as \"Authorization: Bearer <key>\"."
        })
        |> halt()
    end
  end
end
