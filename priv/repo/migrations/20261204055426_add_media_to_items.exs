defmodule Stash.Repo.Migrations.AddMediaToItems do
  use Ecto.Migration

  def change do
    alter table(:items) do
      # What yt-dlp reported about a video/audio link (title, duration, uploader…)
      add :media, :map
      # nil (not media) | available | queued | downloading | downloaded | failed
      add :media_status, :string
      add :media_error, :string
    end
  end
end
