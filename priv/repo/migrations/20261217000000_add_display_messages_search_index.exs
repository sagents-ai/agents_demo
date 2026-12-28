defmodule AgentsDemo.Repo.Migrations.AddDisplayMessagesSearchIndex do
  @moduledoc """
  Adds the full-text index behind `AgentsDemo.Conversations.search_conversations/3`.

  The index is built concurrently, so messages can be saved while it is built.
  PostgreSQL can't do that inside a transaction, which is why the migration runs
  without one, and without the migration lock that would hold one open.

  A concurrent build that fails leaves an invalid index behind. Drop it before
  running the migration again.

  PostgreSQL uses the index only for a query with the same expression and the
  same WHERE conditions, the language included. The text is cut because a
  `tsvector` can't be larger than 1 MB: without the cut, saving a very large
  message would fail.
  """

  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    execute("""
    CREATE INDEX CONCURRENTLY sagents_display_messages_search_index
      ON sagents_display_messages
      USING gin (to_tsvector('english'::regconfig, left(content->>'text', 100000)))
      WHERE content_type = 'text' AND message_type IN ('user', 'assistant')
    """)
  end

  def down do
    execute("DROP INDEX CONCURRENTLY sagents_display_messages_search_index")
  end
end
