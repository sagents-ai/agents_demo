defmodule AgentsDemo.ConversationsPagingTest do
  use AgentsDemo.DataCase, async: true

  import Ecto.Query

  alias AgentsDemo.Conversations
  alias AgentsDemo.Conversations.DisplayMessage

  import AgentsDemo.AccountsFixtures
  import AgentsDemo.ConversationsFixtures

  setup do
    scope = user_scope_fixture()
    conversation = conversation_fixture(%{scope: scope})
    %{scope: scope, conversation_id: conversation.id}
  end

  defp rows(scope, conversation_id, count, opts \\ []) do
    for n <- 1..count do
      {:ok, row} =
        Conversations.append_display_message(scope, conversation_id, %{
          message_type: "assistant",
          content_type: "text",
          content: %{"text" => "row #{n}"},
          user_request_seq: Keyword.get(opts, :seq)
        })

      row
    end
  end

  # Gives every row the same timestamp and sequence, so only `id` orders them.
  defp tie(rows) do
    at = ~U[2026-01-01 00:00:00.000000Z]
    ids = Enum.map(rows, & &1.id)

    from(m in DisplayMessage, where: m.id in ^ids)
    |> Repo.update_all(set: [inserted_at: at, sequence: 0])
  end

  defp ids(page), do: Enum.map(page.messages, & &1.id)

  defp transcript_ids(scope, conversation_id) do
    scope |> Conversations.load_display_messages(conversation_id) |> Enum.map(& &1.id)
  end

  describe "load_display_messages_page/3" do
    test "with no cursor, returns the newest rows", %{scope: scope, conversation_id: cid} do
      rows(scope, cid, 5)
      all = transcript_ids(scope, cid)

      page = Conversations.load_display_messages_page(scope, cid, limit: 2)

      assert ids(page) == Enum.take(all, -2)
      assert page.more_before?
      refute page.more_after?
    end

    test "a conversation shorter than the limit is one page", %{
      scope: scope,
      conversation_id: cid
    } do
      rows(scope, cid, 3)

      page = Conversations.load_display_messages_page(scope, cid, limit: 10)

      assert ids(page) == transcript_ids(scope, cid)
      refute page.more_before?
      refute page.more_after?
    end

    test "tied rows page backward without a repeat or a gap", %{
      scope: scope,
      conversation_id: cid
    } do
      scope |> rows(cid, 7) |> tie()
      all = transcript_ids(scope, cid)

      first = Conversations.load_display_messages_page(scope, cid, limit: 2)
      pages = Stream.unfold(first, &page_backward(&1, scope, cid)) |> Enum.to_list()

      # Pages arrive newest first; each is in transcript order.
      assert pages |> Enum.reverse() |> Enum.flat_map(&ids/1) == all
      refute List.last(pages).more_before?
    end

    test "tied rows page forward without a repeat or a gap", %{
      scope: scope,
      conversation_id: cid
    } do
      scope |> rows(cid, 7) |> tie()
      [first_id | rest] = transcript_ids(scope, cid)

      start = Conversations.load_display_messages_page(scope, cid, after: first_id, limit: 2)
      pages = Stream.unfold(start, &page_forward(&1, scope, cid)) |> Enum.to_list()

      assert Enum.flat_map(pages, &ids/1) == rest
      assert hd(pages).more_before?
      refute List.last(pages).more_after?
    end

    test "around a row holds it with its neighbors", %{scope: scope, conversation_id: cid} do
      rows(scope, cid, 7)
      all = transcript_ids(scope, cid)
      middle = Enum.at(all, 3)

      page = Conversations.load_display_messages_page(scope, cid, around: middle, limit: 5)

      assert ids(page) == Enum.slice(all, 1, 5)
      assert page.more_before?
      assert page.more_after?
    end

    test "around the first and last rows", %{scope: scope, conversation_id: cid} do
      rows(scope, cid, 5)
      all = transcript_ids(scope, cid)

      # Up to div(limit, 2) rows before the cursor and the rest after. A side
      # that runs short does not lend its share to the other.
      first = Conversations.load_display_messages_page(scope, cid, around: hd(all), limit: 4)
      assert ids(first) == Enum.take(all, 2)
      refute first.more_before?
      assert first.more_after?

      last =
        Conversations.load_display_messages_page(scope, cid, around: List.last(all), limit: 4)

      assert ids(last) == Enum.take(all, -3)
      assert last.more_before?
      refute last.more_after?
    end

    test "around with a limit of 1 does not claim either end", %{
      scope: scope,
      conversation_id: cid
    } do
      rows(scope, cid, 3)
      middle = scope |> transcript_ids(cid) |> Enum.at(1)

      page = Conversations.load_display_messages_page(scope, cid, around: middle, limit: 1)

      assert ids(page) == [middle]
      assert page.more_before?
      assert page.more_after?
    end

    test "a cursor that is not a row of this conversation gives an empty page", %{
      scope: scope,
      conversation_id: cid
    } do
      rows(scope, cid, 3)
      other = conversation_fixture(%{scope: scope})
      [foreign] = rows(scope, other.id, 1)
      empty = %{messages: [], more_before?: false, more_after?: false}

      assert Conversations.load_display_messages_page(scope, cid, before: foreign.id, limit: 2) ==
               empty

      assert Conversations.load_display_messages_page(scope, cid, after: "not-a-uuid", limit: 2) ==
               empty
    end

    test "a conversation outside the scope gives an empty page", %{
      scope: scope,
      conversation_id: cid
    } do
      [row] = rows(scope, cid, 1)
      stranger = user_scope_fixture()

      assert %{messages: []} = Conversations.load_display_messages_page(stranger, cid, limit: 2)

      assert %{messages: []} =
               Conversations.load_display_messages_page(stranger, cid, around: row.id, limit: 2)
    end

    test "rejects a limit that is not a positive integer", %{scope: scope, conversation_id: cid} do
      for opts <- [[], [limit: 0], [limit: -1], [limit: "10"]] do
        assert_raise ArgumentError, fn ->
          Conversations.load_display_messages_page(scope, cid, opts)
        end
      end
    end

    test "rejects more than one cursor", %{scope: scope, conversation_id: cid} do
      [a, b] = rows(scope, cid, 2)

      assert_raise ArgumentError, fn ->
        Conversations.load_display_messages_page(scope, cid, before: a.id, after: b.id, limit: 2)
      end
    end
  end

  defp page_backward(nil, _scope, _cid), do: nil

  defp page_backward(page, scope, cid) do
    next =
      if page.more_before? do
        Conversations.load_display_messages_page(scope, cid,
          before: hd(page.messages).id,
          limit: 2
        )
      end

    {page, next}
  end

  defp page_forward(nil, _scope, _cid), do: nil

  defp page_forward(page, scope, cid) do
    next =
      if page.more_after? do
        Conversations.load_display_messages_page(scope, cid,
          after: List.last(page.messages).id,
          limit: 2
        )
      end

    {page, next}
  end

  describe "load_user_request_display_messages/3" do
    test "returns only that user request's rows, in order", %{
      scope: scope,
      conversation_id: cid
    } do
      rows(scope, cid, 2, seq: 1)
      second = rows(scope, cid, 3, seq: 2)
      rows(scope, cid, 1, seq: 3)

      assert scope
             |> Conversations.load_user_request_display_messages(cid, 2)
             |> Enum.map(& &1.id) == Enum.map(second, & &1.id)
    end

    test "is empty outside the scope", %{scope: scope, conversation_id: cid} do
      rows(scope, cid, 2, seq: 1)

      assert Conversations.load_user_request_display_messages(user_scope_fixture(), cid, 1) == []
    end
  end

  describe "get_user_request/3" do
    test "returns the recorded user request, or nil", %{scope: scope, conversation_id: cid} do
      assert Conversations.get_user_request(scope, cid, 1) == nil

      {:ok, _recorded} =
        Conversations.complete_user_request(
          scope,
          cid,
          %{seq: 1, status: "completed", completed_at: DateTime.utc_now()},
          []
        )

      assert %{seq: 1, status: "completed"} = Conversations.get_user_request(scope, cid, 1)
      assert Conversations.get_user_request(user_scope_fixture(), cid, 1) == nil
    end
  end
end
