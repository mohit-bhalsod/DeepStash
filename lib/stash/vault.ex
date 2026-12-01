defmodule Stash.Vault do
  @moduledoc """
  The folder on disk where Stash keeps its own copy of every saved file.

  Files live at `files/YYYY/MM/<hash-prefix>-<name>` relative to the vault
  directory, so the vault stays browsable without the app.
  """

  @doc "Absolute path of the vault directory."
  def dir, do: Application.fetch_env!(:stash, :vault_dir)

  @doc "Absolute path for a path stored on an item."
  def path(relative), do: Path.join(dir(), relative)

  @doc "SHA-256 of a file, as lowercase hex, computed without loading it into memory."
  def sha256(path) do
    path
    |> File.stream!(1_048_576)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  end

  @doc """
  Copies `source` into the vault. Returns the relative path it was stored at.
  """
  def store(source, filename, sha256, now \\ DateTime.utc_now()) do
    month = now |> Calendar.strftime("%Y/%m")

    relative =
      Path.join(["files", month, "#{String.slice(sha256, 0, 12)}-#{safe_name(filename)}"])

    dest = path(relative)

    with :ok <- File.mkdir_p(Path.dirname(dest)),
         :ok <- File.cp(source, dest) do
      {:ok, relative}
    end
  end

  @doc "Removes a stored file. Missing files are ignored."
  def delete(nil), do: :ok

  def delete(relative) do
    case File.rm(path(relative)) do
      :ok -> :ok
      {:error, :enoent} -> :ok
      error -> error
    end
  end

  @doc "A filename that is safe on Linux, macOS and Windows."
  def safe_name(filename) do
    base = filename |> Path.basename() |> String.trim()
    ext = Path.extname(base)
    stem = Path.rootname(base)

    clean = fn s ->
      s
      |> String.replace(~r/[^\p{L}\p{N}._\- ]+/u, "_")
      |> String.replace(~r/\s+/u, " ")
      |> String.replace(~r/^[\s.]+|[\s.]+$/u, "")
    end

    stem = stem |> clean.() |> String.slice(0, 100)
    ext = ext |> clean.() |> String.slice(0, 20)

    case {stem, ext} do
      {"", ""} -> "file"
      {"", ext} -> "file" <> ensure_dot(ext)
      {stem, ""} -> stem
      {stem, ext} -> stem <> ensure_dot(ext)
    end
  end

  defp ensure_dot("." <> _ = ext), do: ext
  defp ensure_dot(ext), do: "." <> ext
end
