defmodule AgentsDemoWeb.ChatLiveLateEventTest do
  @moduledoc """
  A few events of the previous conversation's agent can already be in the
  LiveView's mailbox when it unsubscribes. The page ignores them.
  """
  use AgentsDemoWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import AgentsDemo.AccountsFixtures
  import AgentsDemo.ConversationsFixtures

  alias AgentsDemo.Agents.Coordinator
  alias LangChain.MessageDelta

  test "events of an agent the page does not show are dropped", %{conn: conn} do
    user = user_fixture()
    scope = user_scope_fixture(user)
    shown = conversation_fixture(%{scope: scope})
    other = conversation_fixture(%{scope: scope})

    {:ok, view, _html} =
      conn |> log_in_user(user) |> live(~p"/chat?conversation_id=#{shown.id}")

    send(view.pid, text_event(other.id, "Late text"))
    refute render(view) =~ "Late text"

    send(view.pid, text_event(shown.id, "Current text"))
    assert render(view) =~ "Current text"
  end

  defp text_event(conversation_id, text) do
    delta = MessageDelta.new!(%{role: :assistant, content: text, status: :incomplete})
    {:agent, Coordinator.conversation_agent_id(conversation_id), {:llm_deltas, [delta]}}
  end
end
