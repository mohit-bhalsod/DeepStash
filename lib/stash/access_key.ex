defmodule Stash.AccessKey do
  @moduledoc """
  The secret that lets other devices use Stash.

  Requests from this computer need no key. Everything else does: phones get
  it from the QR code (and keep it in their session), the browser extension
  and the Windows scripts send it as `Authorization: Bearer <key>`.

  The key is created on first use and kept in `<vault>/.access-key`.
  """

  alias Stash.Vault

  @doc "The current key, created if there isn't one yet."
  def get do
    case File.read(path()) do
      {:ok, contents} ->
        case String.trim(contents) do
          key when byte_size(key) >= 20 -> key
          _ -> write_new()
        end

      {:error, :enoent} ->
        create()

      {:error, reason} ->
        raise "Cannot read the access key at #{path()}: #{:file.format_error(reason)}"
    end
  end

  @doc "Replaces the key. Phones, the extension and scripts must be connected again."
  def reset, do: write_new()

  @doc "Whether `candidate` is the current key."
  def valid?(candidate) when is_binary(candidate) and candidate != "",
    do: Plug.Crypto.secure_compare(candidate, get())

  def valid?(_), do: false

  @doc """
  A short, non-secret stand-in for the key, stored in phone sessions so that
  resetting the key signs them out.
  """
  def fingerprint(key \\ get()) do
    :crypto.hash(:sha256, key) |> Base.url_encode64(padding: false) |> binary_part(0, 16)
  end

  defp path, do: Path.join(Vault.dir(), ".access-key")

  defp generate, do: :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)

  # Two first requests at once must agree on one key.
  defp create do
    key = generate()
    File.mkdir_p!(Path.dirname(path()))

    case File.write(path(), key, [:exclusive]) do
      :ok ->
        restrict(path())
        key

      {:error, :eexist} ->
        get()

      {:error, reason} ->
        raise "Cannot save the access key at #{path()}: #{:file.format_error(reason)}"
    end
  end

  defp write_new do
    key = generate()
    File.mkdir_p!(Path.dirname(path()))
    File.write!(path(), key)
    restrict(path())
    key
  end

  defp restrict(path), do: File.chmod(path, 0o600)
end
