defmodule Stash.Repo.Migrations.CreateItems do
  use Ecto.Migration

  # Columns copied into the full-text index. Keep in sync with the triggers below.
  @fts_columns ~w(title description url body tags original_filename)

  def up do
    create table(:items) do
      add :kind, :string, null: false
      add :status, :string, null: false, default: "ready"
      add :error, :string

      add :title, :string
      add :description, :text
      add :body, :text
      add :tags, {:array, :string}, null: false, default: "[]"

      # links
      add :url, :string
      add :site_name, :string
      add :image_url, :string

      # files (path is relative to the vault directory)
      add :file_path, :string
      add :original_filename, :string
      add :mime_type, :string
      add :size, :integer
      add :sha256, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:items, [:url])
    create unique_index(:items, [:sha256])
    create index(:items, [:kind])
    create index(:items, [:inserted_at])

    cols = Enum.join(@fts_columns, ", ")
    new_cols = Enum.map_join(@fts_columns, ", ", &"new.#{&1}")
    old_cols = Enum.map_join(@fts_columns, ", ", &"old.#{&1}")

    # External-content FTS5 table: stores only the index, reads text from `items`.
    execute """
    CREATE VIRTUAL TABLE items_fts USING fts5(
      #{cols},
      content='items',
      content_rowid='id',
      tokenize='porter unicode61 remove_diacritics 2'
    )
    """

    execute """
    CREATE TRIGGER items_fts_ai AFTER INSERT ON items BEGIN
      INSERT INTO items_fts(rowid, #{cols}) VALUES (new.id, #{new_cols});
    END
    """

    execute """
    CREATE TRIGGER items_fts_ad AFTER DELETE ON items BEGIN
      INSERT INTO items_fts(items_fts, rowid, #{cols}) VALUES ('delete', old.id, #{old_cols});
    END
    """

    execute """
    CREATE TRIGGER items_fts_au AFTER UPDATE ON items BEGIN
      INSERT INTO items_fts(items_fts, rowid, #{cols}) VALUES ('delete', old.id, #{old_cols});
      INSERT INTO items_fts(rowid, #{cols}) VALUES (new.id, #{new_cols});
    END
    """
  end

  def down do
    execute "DROP TRIGGER IF EXISTS items_fts_au"
    execute "DROP TRIGGER IF EXISTS items_fts_ad"
    execute "DROP TRIGGER IF EXISTS items_fts_ai"
    execute "DROP TABLE IF EXISTS items_fts"
    drop table(:items)
  end
end
