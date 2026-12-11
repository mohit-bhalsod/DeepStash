defmodule StashWeb.Api.StatusController do
  @moduledoc """
  `GET /api/ping`: lets the extension and the Windows installer check the
  address and access key without saving anything.
  """
  use StashWeb, :controller

  def show(conn, _params), do: json(conn, %{ok: true, app: "stash"})
end
