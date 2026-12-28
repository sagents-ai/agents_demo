defmodule AgentsDemo.ConversationsSearchTest do
  use AgentsDemo.DataCase, async: true

  import AgentsDemo.AccountsFixtures
  import AgentsDemo.ConversationsFixtures
  import Ecto.Query

  alias AgentsDemo.Conversations
  alias AgentsDemo.Conversations.Conversation
  alias AgentsDemo.Conversations.DisplayMessage

  @opening "I want to keep going with the device upgrades to macOS"

  setup do
    %{scope: user_scope_fixture()}
  end

  # A conversation holding `texts` as user messages.
  defp conversation(scope, title, texts) do
    conversation = conversation_fixture(%{scope: scope, title: title})
    for text <- texts, do: text_message_fixture(scope, conversation.id, %{text: text})
    conversation
  end

  defp row(scope, conversation, message_type, content_type, content) do
    {:ok, row} =
      Conversations.append_display_message(scope, conversation.id, %{
        message_type: message_type,
        content_type: content_type,
        content: content
      })

    row
  end

  defp age(conversation, days) do
    at = DateTime.add(DateTime.utc_now(), -days, :day)

    from(c in Conversation, where: c.id == ^conversation.id)
    |> Repo.update_all(set: [last_message_at: at])
  end

  defp found_ids(scope, query, opts \\ []) do
    scope |> Conversations.search_conversations(query, opts) |> Enum.map(& &1.conversation_id)
  end

  describe "search_conversations/3 matching" do
    test "a whole sentence finds the conversation it is about, ranked first", %{scope: scope} do
      upgrades =
        conversation(scope, "Fleet work", ["Plan the macOS upgrade for the design team's devices"])

      # Repeats two of the sentence's common words, and has none of its subject.
      conversation(scope, "Running", ["Keep going! If you keep going, the hill ends"])

      conversation(scope, "Dinner", ["What should I cook tonight?"])

      assert [first | _rest] = results = Conversations.search_conversations(scope, @opening)
      assert first.conversation_id == upgrades.id
      refute "Dinner" in Enum.map(results, & &1.title)
    end

    test "returns the documented shape", %{scope: scope} do
      conversation = conversation(scope, "Fleet work", [])

      {:ok, row} =
        Conversations.append_display_message(scope, conversation.id, %{
          message_type: "assistant",
          content_type: "text",
          content: %{"text" => "The macOS upgrade is ready"},
          user_request_seq: 3
        })

      assert [result] = Conversations.search_conversations(scope, "upgrades")
      assert result.conversation_id == conversation.id
      assert result.title == "Fleet work"
      assert %DateTime{} = result.last_message_at
      assert is_float(result.score)

      assert [fragment] = result.fragments
      assert fragment.display_message_id == row.id
      assert fragment.user_request_seq == 3
      assert fragment.role == :assistant
      assert fragment.text =~ "macOS upgrade"
      assert fragment.inserted_at == row.inserted_at
      assert is_float(fragment.score)
    end

    test "finds a conversation whose user request has not finished", %{scope: scope} do
      conversation = conversation_fixture(%{scope: scope, title: "Fleet"})

      {:ok, _row} =
        Conversations.append_display_message(scope, conversation.id, %{
          message_type: "user",
          content_type: "text",
          content: %{"text" => "Upgrade the laptops"},
          user_request_seq: 1
        })

      assert Conversations.user_requests_by_seq(scope, conversation.id) == %{}
      assert found_ids(scope, "laptops") == [conversation.id]
    end

    test "alternatives, including ones of two words, match any of them", %{scope: scope} do
      conversation = conversation(scope, "Fleet", ["Start the upgrade"])

      assert found_ids(scope, "mac os|upgrade") == [conversation.id]
      assert found_ids(scope, "linux OR upgrade") == [conversation.id]
    end

    test "a leading minus does not exclude the word", %{scope: scope} do
      conversation = conversation(scope, "Fleet", ["Start the upgrade"])
      assert found_ids(scope, "-upgrade") == [conversation.id]
    end

    test "words in quotes match as a phrase", %{scope: scope} do
      phrase = conversation(scope, "A", ["the staging group is ready"])
      conversation(scope, "B", ["this group is not in staging"])

      assert found_ids(scope, ~s("staging group")) == [phrase.id]
    end

    test "text outside ASCII is kept whole", %{scope: scope} do
      conversation = conversation(scope, "Voyage", ["on va à la plage"])
      assert found_ids(scope, "à plage") == [conversation.id]
    end

    test "odd input returns no results and does not raise", %{scope: scope} do
      conversation(scope, "Fleet", ["Start the upgrade"])

      for query <- ["", "   ", "|", "- | -", "or", "& ! ( ) : *", "the and of", ~s("), ~s("")] do
        assert Conversations.search_conversations(scope, query) == [],
               "expected no results for #{inspect(query)}"
      end
    end

    test "an unclosed quote is ignored", %{scope: scope} do
      conversation = conversation(scope, "Fleet", ["Start the upgrade"])
      assert found_ids(scope, ~s("upgrade)) == [conversation.id]
    end

    test "tool calls, tool results, thinking and narration don't match", %{scope: scope} do
      conversation = conversation_fixture(%{scope: scope, title: "Fleet"})

      row(scope, conversation, "assistant", "tool_call", %{
        "call_id" => "c1",
        "name" => "zebra",
        "arguments" => %{"text" => "zebra"}
      })

      row(scope, conversation, "tool", "tool_result", %{
        "tool_call_id" => "c1",
        "name" => "zebra",
        "content" => "zebra",
        "text" => "zebra"
      })

      row(scope, conversation, "assistant", "thinking", %{"text" => "zebra"})

      row(scope, conversation, "assistant", "text", %{
        "text" => "zebra",
        "utterance" => "narration"
      })

      assert found_ids(scope, "zebra") == []

      row(scope, conversation, "assistant", "text", %{"text" => "zebra", "utterance" => "answer"})
      assert found_ids(scope, "zebra") == [conversation.id]
    end

    test "a match on the title alone is returned, without excerpts", %{scope: scope} do
      conversation = conversation(scope, "macOS upgrades", ["Let's start"])

      assert [%{fragments: []} = result] = Conversations.search_conversations(scope, "upgrade")
      assert result.conversation_id == conversation.id
    end
  end

  describe "search_conversations/3 ranking" do
    test "of two equal matches, the more recent conversation comes first", %{scope: scope} do
      newer = conversation(scope, "A", ["Upgrade the laptops"])
      older = conversation(scope, "B", ["Upgrade the laptops"])
      age(newer, 1)
      age(older, 10)

      assert found_ids(scope, "laptops") == [newer.id, older.id]
    end

    test "a title match lifts a conversation over an equal one", %{scope: scope} do
      plain = conversation(scope, "Other", ["Upgrade the laptops"])
      titled = conversation(scope, "Laptops", ["Upgrade the laptops"])
      age(plain, 1)
      age(titled, 1)

      assert found_ids(scope, "laptops") == [titled.id, plain.id]
    end
  end

  describe "search_conversations/3 scope" do
    test "another user's conversations are never returned", %{scope: scope} do
      other_scope = user_scope_fixture()
      conversation(other_scope, "Plain", ["Upgrade the laptops"])
      conversation(other_scope, "Laptops", ["Hello"])

      assert found_ids(scope, "laptops") == []
      assert length(found_ids(other_scope, "laptops")) == 2
    end
  end

  describe "search_conversations/3 options" do
    test ":since leaves out older conversations, by row and by title", %{scope: scope} do
      recent = conversation(scope, "A", ["Upgrade the laptops"])
      old = conversation(scope, "B", ["Upgrade the laptops"])
      old_title = conversation(scope, "Laptops", ["Hello"])
      age(old, 30)
      age(old_title, 30)

      since = DateTime.add(DateTime.utc_now(), -7, :day)
      assert found_ids(scope, "laptops", since: since) == [recent.id]
    end

    test ":exclude_conversation_ids leaves them out, by row and by title", %{scope: scope} do
      kept = conversation(scope, "A", ["Upgrade the laptops"])
      excluded = conversation(scope, "Laptops", ["Upgrade the laptops"])

      assert found_ids(scope, "laptops", exclude_conversation_ids: [excluded.id]) == [kept.id]
    end

    test ":limit caps the conversations", %{scope: scope} do
      for n <- 1..10, do: conversation(scope, "C#{n}", ["Upgrade the laptops"])

      assert length(found_ids(scope, "laptops", limit: 2)) == 2
      assert length(found_ids(scope, "laptops")) == 8
    end

    test ":fragments_per_conversation caps the excerpts", %{scope: scope} do
      conversation(scope, "A", for(n <- 1..5, do: "Laptop number #{n}"))

      assert [%{fragments: fragments}] = Conversations.search_conversations(scope, "laptops")
      assert length(fragments) == 3

      assert [%{fragments: [_only]}] =
               Conversations.search_conversations(scope, "laptops", fragments_per_conversation: 1)
    end
  end

  describe "the search index" do
    test "a message with more than 1 MB of distinct words is saved and searchable", %{
      scope: scope
    } do
      words = Enum.map_join(1..150_000, " ", &"w#{&1}x")
      assert byte_size(words) > 1_048_576

      conversation = conversation(scope, "Paste", ["pineapple " <> words])

      assert found_ids(scope, "pineapple") == [conversation.id]
    end

    test "the row query uses it", %{scope: scope} do
      conversation = conversation(scope, "A", ["Upgrade the laptops"])

      # With only a few rows the planner reads them all through any index. These
      # make the word the selective condition.
      now = DateTime.utc_now()

      rows =
        for n <- 1..1_000 do
          %{
            conversation_id: conversation.id,
            message_type: "user",
            content_type: "text",
            content: %{"text" => "message number #{n}"},
            inserted_at: now
          }
        end

      Repo.insert_all(DisplayMessage, rows)

      # New rows wait in the index's pending list until vacuum moves them in,
      # and a long list makes the planner avoid the index.
      Repo.query!("SELECT gin_clean_pending_list('sagents_display_messages_search_index')")
      Repo.query!("ANALYZE sagents_display_messages")

      {sql, params} = capture_row_query(fn -> found_ids(scope, "laptops") end)

      Repo.query!("SET LOCAL enable_seqscan = off")
      plan = Repo.query!("EXPLAIN " <> sql, params).rows |> List.flatten() |> Enum.join("\n")

      assert plan =~ "sagents_display_messages_search_index"
    end
  end

  # The SQL and parameters of the first query that reads display messages.
  defp capture_row_query(fun) do
    test_pid = self()
    handler = "capture-#{System.unique_integer([:positive])}"
    table = DisplayMessage.__schema__(:source)

    :telemetry.attach(
      handler,
      [:agents_demo, :repo, :query],
      &__MODULE__.forward_query/4,
      %{test_pid: test_pid, table: table}
    )

    fun.()
    :telemetry.detach(handler)

    assert_received {:row_query, sql, params}
    {sql, params}
  end

  # Telemetry handlers are global and run in the process that made the query,
  # so queries of other tests are left out by pid.
  def forward_query(_event, _measurements, meta, %{test_pid: test_pid, table: table}) do
    if self() == test_pid and meta.source == table,
      do: send(test_pid, {:row_query, meta.query, meta.params})
  end
end
