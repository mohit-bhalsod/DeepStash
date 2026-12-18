defmodule Stash.Items.Item do
  @moduledoc """
  A single thing saved in Stash: a link, a file copied into the vault, or a note.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @kinds ~w(link file note)
  @statuses ~w(pending ready failed)
  @media_statuses ~w(available queued downloading downloaded failed)
  @max_description 5000

  schema "items" do
    field :kind, :string
    field :status, :string, default: "ready"
    field :error, :string

    field :title, :string
    # Filled by background work from the page or video; replaced on every fetch.
    field :description, :string
    # Written by the person who saved the item; background work never changes it.
    field :user_description, :string
    field :body, :string
    field :tags, {:array, :string}, default: []

    field :url, :string
    field :site_name, :string
    field :image_url, :string

    field :file_path, :string
    field :original_filename, :string
    field :mime_type, :string
    field :size, :integer
    field :sha256, :string

    # Video/audio found behind a link by yt-dlp. `file_*` fields above hold the
    # downloaded copy once `media_status` is "downloaded".
    field :media, :map
    field :media_status, :string
    field :media_error, :string

    # Highlighted search excerpt, only set by search queries.
    field :snippet, :string, virtual: true

    timestamps(type: :utc_datetime)
  end

  def kinds, do: @kinds
  def max_description, do: @max_description

  @doc false
  def changeset(item, attrs) do
    item
    |> cast(attrs, [
      :kind,
      :status,
      :error,
      :title,
      :description,
      :user_description,
      :body,
      :tags,
      :url,
      :site_name,
      :image_url,
      :file_path,
      :original_filename,
      :mime_type,
      :size,
      :sha256,
      :media,
      :media_status,
      :media_error
    ])
    |> validate_required([:kind, :status])
    |> validate_inclusion(:kind, @kinds)
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:media_status, @media_statuses)
    |> validate_length(:user_description, max: @max_description)
    |> validate_kind()
    |> unique_constraint(:url, message: "is already saved")
    |> unique_constraint(:sha256, message: "this file is already saved")
  end

  defp validate_kind(changeset) do
    case get_field(changeset, :kind) do
      "link" -> changeset |> validate_required([:url]) |> validate_url(:url)
      "file" -> validate_required(changeset, [:file_path, :original_filename, :sha256, :size])
      "note" -> validate_required(changeset, [:body])
      _ -> changeset
    end
  end

  defp validate_url(changeset, field) do
    validate_change(changeset, field, fn _, value ->
      case URI.parse(value) do
        %URI{scheme: scheme, host: host}
        when scheme in ["http", "https"] and host not in [nil, ""] ->
          []

        _ ->
          [{field, "must be an http(s) URL"}]
      end
    end)
  end
end
