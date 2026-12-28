defmodule AgentsDemo.Agents.CoordinatorSessionStartTest do
  @moduledoc """
  This app runs Sagents under `:horde` in every environment, tests included.
  A session started from a test process builds its agent in that process: the
  agent sees the test's stubs, and the hosting node does not build it again in
  a supervisor process that has none of them.
  """
  use AgentsDemo.DataCase, async: false
  use Mimic

  import AgentsDemo.AccountsFixtures

  alias AgentsDemo.Agents.{Coordinator, Factory}
  alias AgentsDemo.Conversations

  setup do
    user = user_fixture()
    scope = %AgentsDemo.Accounts.Scope{user: user}
    {:ok, conversation} = Conversations.create_conversation(scope, %{title: "Build"})

    test_pid = self()
    handler_id = "coordinator-session-start-#{conversation.id}"

    :telemetry.attach(
      handler_id,
      [:sagents, :agent, :built],
      fn _event, _measurements, metadata, _config ->
        send(test_pid, {:built_on_host, metadata})
      end,
      nil
    )

    on_exit(fn ->
      :telemetry.detach(handler_id)
      Coordinator.stop_conversation_session(conversation.id)
    end)

    %{scope: scope, conversation: conversation}
  end

  test "runs under :horde" do
    assert :horde == Sagents.ProcessSupervisor.distribution_type()
  end

  test "builds the agent once, in the calling process, with its stubs",
       %{scope: scope, conversation: conversation} do
    test_pid = self()

    # Private-mode stub: visible only to this test process, as an eval's
    # feature-flag stubs are.
    stub(Factory, :create_agent, fn agent_id, config ->
      send(test_pid, {:factory_ran_in, self()})
      {:ok, agent, opts} = call_original(Factory, :create_agent, [agent_id, config])
      {:ok, %{agent | base_system_prompt: "built with the test's stub"}, opts}
    end)

    assert {:ok, %{agent_id: agent_id}} =
             Coordinator.start_conversation_session(conversation.id, scope: scope)

    assert_received {:factory_ran_in, ^test_pid}
    refute_received {:factory_ran_in, _other_process}
    refute_received {:built_on_host, _metadata}

    assert {:ok, agent} = Sagents.AgentServer.get_agent(agent_id)
    assert agent.base_system_prompt == "built with the test's stub"
  end

  test "a stopped conversation can start an agent again at once",
       %{scope: scope, conversation: conversation} do
    assert {:ok, %{pid: first}} =
             Coordinator.start_conversation_session(conversation.id, scope: scope)

    assert {:ok, :stopped} = Coordinator.stop_conversation_session(conversation.id)
    assert {:ok, false} = Coordinator.fetch_session_running(conversation.id)

    assert {:ok, %{agent_id: agent_id, pid: second}} =
             Coordinator.start_conversation_session(conversation.id, scope: scope)

    assert second != first
    assert :idle == Sagents.AgentServer.get_status(agent_id)
  end

  test "an ended conversation can start an agent again at once",
       %{scope: scope, conversation: conversation} do
    assert {:ok, %{pid: first}} =
             Coordinator.start_conversation_session(conversation.id, scope: scope)

    assert :ok = Coordinator.end_conversation_session(conversation.id)

    assert {:ok, %{agent_id: agent_id, pid: second}} =
             Coordinator.start_conversation_session(conversation.id, scope: scope)

    assert second != first
    assert :idle == Sagents.AgentServer.get_status(agent_id)
  end
end
