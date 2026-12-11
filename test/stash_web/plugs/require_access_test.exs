defmodule StashWeb.Plugs.RequireAccessTest do
  use StashWeb.ConnCase

  alias Stash.{AccessKey, Vault}

  setup do
    on_exit(fn -> File.rm_rf(Vault.dir()) end)
    :ok
  end

  defp from_phone(conn), do: %{conn | remote_ip: {192, 168, 1, 50}}

  test "this computer needs no key", %{conn: conn} do
    assert conn |> get(~p"/") |> html_response(200) =~ "capture-form"
  end

  test "other devices without the key are turned away", %{conn: conn} do
    conn = conn |> from_phone() |> get(~p"/")
    assert html_response(conn, 403) =~ "This Stash is private"

    conn = build_conn() |> from_phone() |> get(~p"/?key=wrong")
    assert html_response(conn, 403)
  end

  test "the key from the QR code signs a device in and leaves the address bar", %{conn: conn} do
    key = AccessKey.get()

    conn = conn |> from_phone() |> get(~p"/?#{[key: key, q: "milk"]}")
    assert redirected_to(conn) == ~p"/?q=milk"

    conn = conn |> recycle() |> from_phone() |> get(~p"/?q=milk")
    assert html_response(conn, 200) =~ "capture-form"
  end

  test "a new key signs devices out", %{conn: conn} do
    conn = conn |> from_phone() |> get(~p"/?#{[key: AccessKey.get()]}")
    AccessKey.reset()

    conn = conn |> recycle() |> from_phone() |> get(~p"/")
    assert html_response(conn, 403)
  end

  test "saved files are private too", %{conn: conn} do
    conn = conn |> from_phone() |> get(~p"/items/1/file")
    assert conn.status == 403
  end

  test "IPv4-mapped loopback counts as this computer" do
    conn = %{build_conn() | remote_ip: {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}}
    assert StashWeb.Plugs.RequireAccess.local?(conn)
    refute StashWeb.Plugs.RequireAccess.local?(from_phone(build_conn()))
  end
end
