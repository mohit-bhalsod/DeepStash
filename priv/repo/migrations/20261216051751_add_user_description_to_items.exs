defmodule Stash.Repo.Migrations.AddUserDescriptionToItems do
  use Ecto.Migration

  # `description` is filled by background work (a page's or video's own
  # description) and is overwritten on every fetch. `user_description` is what
  # the person wrote about the item and is never touched by background work.
  #
  # Both are searchable, so the full-text index is rebuilt with the new column.

  @old_fts_columns ~w(title description url body tags original_filename)
  @new_fts_columns ~w(title description url body tags original_filename user_description)

  def up do
    alter table(:items) do
      add :user_description, :text
    end

    flush()

    drop_fts()
    create_fts(@new_fts_columns)
  end

  def down do
    drop_fts()

    alter table(:items) do
      remove :user_description
    end

    flush()

    create_fts(@old_fts_columns)
  end

  defp drop_fts do
    execute "DROP TRIGGER IF EXISTS items_fts_au"
    execute "DROP TRIGGER IF EXISTS items_fts_ad"
    execute "DROP TRIGGER IF EXISTS items_fts_ai"
    execute "DROP TABLE IF EXISTS items_fts"
  end

  defp create_fts(columns) do
    cols = Enum.join(columns, ", ")
    new_cols = Enum.map_join(columns, ", ", &"new.#{&1}")
    old_cols = Enum.map_join(columns, ", ", &"old.#{&1}")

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

    # Index the rows already saved.
    execute "INSERT INTO items_fts(items_fts) VALUES ('rebuild')"
  end
end
