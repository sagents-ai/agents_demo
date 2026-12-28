defmodule AgentsDemoWeb.StreamingMessageTest do
  @moduledoc """
  A page that joins partway through a message receives only the deltas that
  remain, so a streaming tool call can lack the name that was sent before.
  """
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias AgentsDemoWeb.ChatComponents
  alias LangChain.Message.ToolCall
  alias LangChain.MessageDelta

  defp render_tool_call(attrs) do
    call = ToolCall.new!(Map.merge(%{status: :incomplete, type: :function, index: 0}, attrs))
    delta = MessageDelta.new!(%{role: :assistant, status: :incomplete, tool_calls: [call]})
    merged = MessageDelta.merge_deltas([delta])

    render_component(&ChatComponents.streaming_message/1, streaming_delta: merged)
  end

  test "draws a tool call that has a name" do
    assert render_tool_call(%{call_id: "call_1", name: "web_search"}) =~ "Web search"
  end

  test "draws no tool call for one whose name was sent before the page joined" do
    arguments = ~s({"query": "elix)

    assert render_tool_call(%{arguments: arguments}) ==
             render_component(&ChatComponents.streaming_message/1,
               streaming_delta:
                 MessageDelta.merge_deltas([
                   MessageDelta.new!(%{role: :assistant, status: :incomplete})
                 ])
             )
  end
end
