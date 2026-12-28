defmodule AgentsDemo.Agents.CoordinatorEndAllSessionsTest do
  @moduledoc """
  Ending every agent of one owner, as deleting their account needs.
  """
  use AgentsDemo.DataCase, async: false
  use Mimic

  import AgentsDemo.AccountsFixtures
  import AgentsDemo.ConversationsFixtures

  alias AgentsDemo.Agents.Coordinator
  alias Sagents.{AgentServer, AgentsDynamicSupervisor}

  setup do
    %{scope: user_scope_fixture(), other_scope: user_scope_fixture()}
  end

  defp running_conversation(scope) do
    conversation = conversation_fixture(%{scope: scope})
    {:ok, _session} = Coordinator.start_conversation_session(conversation.id, scope: scope)
    on_exit(fn -> Coordinator.end_conversation_session(conversation.id) end)
    conversation
  end

  defp running?(conversation), do: Coordinator.session_running?(conversation.id)

  test "ends the agents of the scope's conversations and no others",
       %{scope: scope, other_scope: other_scope} do
    first = running_conversation(scope)
    second = running_conversation(scope)
    _not_running = conversation_fixture(%{scope: scope})
    others = running_conversation(other_scope)

    assert :ok = Coordinator.end_all_conversation_sessions(scope)

    refute running?(first)
    refute running?(second)
    assert running?(others)
  end

  test "looks up only the conversations whose agents are running", %{scope: scope} do
    running = running_conversation(scope)
    idle = conversation_fixture(%{scope: scope})
    test_pid = self()

    stub(AgentsDynamicSupervisor, :stop_agent, fn agent_id ->
      send(test_pid, {:stopped, agent_id})
      :ok
    end)

    assert :ok = Coordinator.end_all_conversation_sessions(scope)

    running_id = Coordinator.conversation_agent_id(running.id)
    idle_id = Coordinator.conversation_agent_id(idle.id)
    assert_received {:stopped, ^running_id}
    refute_received {:stopped, ^idle_id}
  end

  test "leaves out agents that do not belong to a conversation", %{scope: scope} do
    stub(AgentServer, :list_running_agents, fn -> ["user-1", "conversation-not-a-uuid"] end)
    reject(&AgentsDynamicSupervisor.stop_agent/1)

    assert :ok = Coordinator.end_all_conversation_sessions(scope)
  end

  test "is an error when the running agents cannot be listed", %{scope: scope} do
    stub(AgentServer, :list_running_agents, fn ->
      raise Sagents.RegistryUnavailableError, operation: :select
    end)

    assert {:error, :registry_unavailable} = Coordinator.end_all_conversation_sessions(scope)
  end

  test "is an error when an agent cannot be stopped", %{scope: scope} do
    _conversation = running_conversation(scope)
    stub(AgentsDynamicSupervisor, :stop_agent, fn _id -> {:error, :registry_unavailable} end)

    assert {:error, :registry_unavailable} = Coordinator.end_all_conversation_sessions(scope)
  end
end
