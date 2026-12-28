defmodule AgentsDemoWeb.ChatLiveSubscriptionRevivalTest do
  @moduledoc """
  When the subscription to the open conversation's agent revives, the
  transcript is reloaded once, so rows the agent saved while the subscription
  was down appear. A revival of some other agent leaves the transcript alone.

  A real revival needs the agent process to die and register again, which a
  test cannot arrange reliably, so the presence diff's report is stubbed.
  Everything after it is real: the presence broadcast, the reload, and the
  render.
  """
  use AgentsDemoWeb.ConnCase, async: false
  use Mimic

  import Phoenix.LiveViewTest
  import AgentsDemo.AccountsFixtures
  import AgentsDemo.ConversationsFixtures

  alias AgentsDemo.Agents.AgentSubscriberSession
  alias AgentsDemo.Agents.Coordinator
  alias AgentsDemo.Conversations

  setup :verify_on_exit!

  setup do
    Mimic.copy(AgentSubscriberSession)

    user = user_fixture()
    scope = user_scope_fixture(user)
    conversation = conversation_fixture(%{scope: scope})

    %{
      conn: log_in_user(build_conn(), user),
      scope: scope,
      conversation_id: conversation.id
    }
  end

  # Written straight to the database, so no event carries it to the LiveView.
  defp unannounced_row(scope, conversation_id, text) do
    {:ok, row} =
      Conversations.append_display_message(scope, conversation_id, %{
        message_type: "assistant",
        content_type: "text",
        content: %{"text" => text},
        user_request_seq: 1
      })

    row
  end

  defp report_revived(view, agent_id) do
    stub(AgentSubscriberSession, :handle_presence_diff_reporting, fn state, _payload ->
      {%{sagents_subs: Map.get(state, :sagents_subs, %{})}, [agent_id]}
    end)

    Mimic.allow(AgentSubscriberSession, self(), view.pid)
  end

  defp presence_diff(view) do
    send(view.pid, %Phoenix.Socket.Broadcast{
      event: "presence_diff",
      payload: %{joins: %{}, leaves: %{}}
    })
  end

  # The conversation opens empty, so the reload is also what replaces the
  # empty state with the transcript.
  test "a revived subscription shows rows saved while it was down", %{
    conn: conn,
    scope: scope,
    conversation_id: conversation_id
  } do
    {:ok, view, _html} = live(conn, ~p"/chat?conversation_id=#{conversation_id}")

    unannounced_row(scope, conversation_id, "Saved while unsubscribed")
    refute has_element?(view, "#messages-list", "Saved while unsubscribed")

    report_revived(view, Coordinator.conversation_agent_id(conversation_id))
    presence_diff(view)

    assert has_element?(view, "#messages-list", "Saved while unsubscribed")
  end

  test "another agent's revival leaves the transcript alone", %{
    conn: conn,
    scope: scope,
    conversation_id: conversation_id
  } do
    # A row on screen at mount, so the list renders and the refute below can
    # only pass because no reload ran.
    unannounced_row(scope, conversation_id, "Already on screen")
    {:ok, view, _html} = live(conn, ~p"/chat?conversation_id=#{conversation_id}")
    assert has_element?(view, "#messages-list", "Already on screen")

    unannounced_row(scope, conversation_id, "Saved while unsubscribed")

    report_revived(view, "conversation-someone-else")
    presence_diff(view)

    refute has_element?(view, "#messages-list", "Saved while unsubscribed")
  end
end
