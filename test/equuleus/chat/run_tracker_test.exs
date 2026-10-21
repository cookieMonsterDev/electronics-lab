defmodule Equuleus.Chat.RunTrackerTest do
  use ExUnit.Case, async: false

  alias Equuleus.Chat
  alias Equuleus.Chat.RunTracker

  @conversation_id 987_654_321

  setup do
    on_exit(fn -> RunTracker.cancel(@conversation_id) end)
    :ok = Chat.subscribe_agent(@conversation_id)
    :ok
  end

  defp start_run do
    {:ok, pid} =
      Task.Supervisor.start_child(Equuleus.TaskSupervisor, fn -> Process.sleep(:infinity) end)

    ref = make_ref()
    :ok = RunTracker.register(@conversation_id, ref, pid)
    {ref, pid}
  end

  test "cancel/1 broadcasts a cancelled stop for the killed run" do
    {ref, pid} = start_run()

    assert {:ok, ^ref} = RunTracker.cancel(@conversation_id)
    assert_receive {:agent_stopped, ^ref, :cancelled}
    refute Process.alive?(pid)
  end

  test "registering a replacement run broadcasts a cancelled stop for the old one" do
    {old_ref, _pid} = start_run()
    {new_ref, _pid} = start_run()

    assert_receive {:agent_stopped, ^old_ref, :cancelled}
    refute_received {:agent_stopped, ^new_ref, _}
    assert %{ref: ^new_ref} = RunTracker.get(@conversation_id)
  end

  test "cancel_all/0 broadcasts a cancelled stop for every run" do
    {ref, _pid} = start_run()

    assert :ok = RunTracker.cancel_all()
    assert_receive {:agent_stopped, ^ref, :cancelled}
    refute RunTracker.get(@conversation_id)
  end
end
