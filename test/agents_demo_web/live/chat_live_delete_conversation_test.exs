defmodule AgentsDemoWeb.ChatLiveDeleteConversationTest do
  @moduledoc """
  Deleting a conversation ends its agent, including a turn that is running.
  """
  use AgentsDemoWeb.ConnCase, async: false
  use Mimic

  import Phoenix.LiveViewTest
  import AgentsDemo.AccountsFixtures
  import AgentsDemo.ConversationsFixtures

  alias AgentsDemo.Agents.Coordinator
  alias AgentsDemo.Conversations
  alias LangChain.ChatModels.ChatAnthropic
  alias LangChain.Message
  alias LangChain.Message.ContentPart
  alias Sagents.{AgentServer, AgentSupervisor}

  # The agent runs in its own Task, so Mimic has to be global.
  setup :set_mimic_global

  setup %{conn: conn} do
    System.put_env("ANTHROPIC_API_KEY", "test_api_key_12345")
    test_pid = self()

    # The agent's model call is held until the test releases it or exits. The
    # app also asks a model for a conversation title, which is answered at once.
    stub(ChatAnthropic, :call, fn _model, messages, _tools ->
      if Enum.any?(messages, &title_request?/1) do
        {:ok, [Message.new_assistant!("A title")]}
      else
        ref = Process.monitor(test_pid)
        send(test_pid, {:model_called, self()})

        receive do
          :continue -> :ok
          {:DOWN, ^ref, :process, _pid, _reason} -> :ok
        end

        {:ok, [Message.new_assistant!("finished")]}
      end
    end)

    user = user_fixture()
    scope = user_scope_fixture(user)
    %{conn: log_in_user(conn, user), scope: scope}
  end

  defp title_request?(message) do
    message.role == :user and
      ContentPart.content_to_string(message.content) =~ "Generate and return the title"
  end

  # Opens the conversation, sends a message, and returns once the turn is held
  # in a model call.
  defp start_turn(conn, conversation) do
    {:ok, view, _html} = live(conn, ~p"/chat?conversation_id=#{conversation.id}")

    view
    |> element("form[phx-submit='send_message']")
    |> render_submit(%{message: "Start something slow"})

    assert_receive {:model_called, task}, 2_000

    {view, Coordinator.conversation_agent_id(conversation.id), task}
  end

  # Ends an agent the test leaves running. The turn finishes first: tests share
  # one database connection, and ending a turn during a query closes it.
  defp finish_turn(conversation, task) do
    {:ok, _pid, _ref} =
      conversation.id |> Coordinator.conversation_agent_id() |> AgentServer.subscribe()

    send(task, :continue)
    assert_receive {:agent, {:status_changed, :idle, _data}}, 2_000
    :ok = Coordinator.end_conversation_session(conversation.id)
  end

  defp delete_in_ui(view, conversation) do
    render_hook(view, "delete_conversation", %{"id" => conversation.id})
  end

  test "ends the running turn of the open conversation", %{conn: conn, scope: scope} do
    conversation = conversation_fixture(%{scope: scope})
    {view, agent_id, turn} = start_turn(conn, conversation)

    {:ok, supervisor} = AgentSupervisor.get_pid(agent_id)
    ref = Process.monitor(supervisor)
    turn_ref = Process.monitor(turn)

    html = delete_in_ui(view, conversation)

    assert html =~ "Current conversation deleted"
    assert_receive {:DOWN, ^ref, :process, ^supervisor, _reason}, 2_000
    assert_receive {:DOWN, ^turn_ref, :process, ^turn, _reason}, 2_000
    assert {:error, :not_running} = AgentServer.fetch_pid(agent_id)

    assert_raise Ecto.NoResultsError, fn ->
      Conversations.get_conversation!(scope, conversation.id)
    end

    # What the agent sent while stopping does not reach the fresh page.
    refute render(view) =~ "Agent execution cancelled"
  end

  test "deletes a conversation whose agent is not running", %{conn: conn, scope: scope} do
    open = conversation_fixture(%{scope: scope})
    other = conversation_fixture(%{scope: scope})
    {view, agent_id, task} = start_turn(conn, open)

    assert delete_in_ui(view, other) =~ "deleted successfully"

    # The open conversation's agent is left alone.
    assert AgentServer.get_status(agent_id) == :running
    finish_turn(open, task)
  end

  test "does not end the agent of another user's conversation", %{conn: conn, scope: scope} do
    conversation = conversation_fixture(%{scope: scope})
    {_view, agent_id, task} = start_turn(conn, conversation)

    {:ok, intruder, _html} = build_conn() |> log_in_user(user_fixture()) |> live(~p"/chat")

    assert delete_in_ui(intruder, conversation) =~ "Conversation not found"
    assert AgentServer.get_status(agent_id) == :running
    finish_turn(conversation, task)
  end

  test "keeps the conversation when its agent cannot be stopped", %{conn: conn, scope: scope} do
    conversation = conversation_fixture(%{scope: scope})
    {:ok, view, _html} = live(conn, ~p"/chat?conversation_id=#{conversation.id}")

    Mimic.copy(Coordinator)
    stub(Coordinator, :end_conversation_session, fn _id -> {:error, :registry_unavailable} end)

    assert delete_in_ui(view, conversation) =~ "This server is restarting"
    assert Conversations.get_conversation!(scope, conversation.id)
  end
end
