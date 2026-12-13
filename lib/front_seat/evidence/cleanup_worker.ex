defmodule FrontSeat.Evidence.CleanupWorker do
  @moduledoc """
  Safety net, not the primary path (ADR-0020):
  `FrontSeat.Evidence.clear_task_evidence/1` already runs at dispatch
  and at every teardown (`FrontSeat.Runtime.StageEffects`,
  `FrontSeat.Tasks.delete_task/2`). This catches whatever that
  missed — a crash mid-teardown, most plausibly — by sweeping evidence
  attached to a task that has sat in a terminal-for-evidence state
  (`:planning`, `:done`, `:cancelled`) longer than
  `evidence_orphan_ttl_hours`. A task in `:running` or `:review` still
  owns its evidence legitimately (the run hasn't ended, or Review
  hasn't acted yet), so it is never touched here.
  """

  use Oban.Worker, queue: :evidence, max_attempts: 3

  import Ecto.Query

  alias FrontSeat.Evidence
  alias FrontSeat.Evidence.Attachment
  alias FrontSeat.Repo
  alias FrontSeat.Tasks
  alias FrontSeat.Tasks.Task

  @terminal_states [:planning, :done, :cancelled]

  @impl Oban.Worker
  def perform(_job) do
    cutoff = DateTime.add(DateTime.utc_now(), -ttl_hours() * 3600, :second)

    cutoff
    |> orphaned_task_ids_query()
    |> Repo.all()
    |> Enum.each(fn task_id -> Evidence.clear_task_evidence(Tasks.get_task!(task_id)) end)

    :ok
  end

  defp ttl_hours, do: Application.fetch_env!(:front_seat, :evidence_orphan_ttl_hours)

  defp orphaned_task_ids_query(cutoff) do
    from e in Attachment,
      join: t in Task,
      on: t.id == e.task_id,
      where: t.state in ^@terminal_states and e.inserted_at < ^cutoff,
      distinct: true,
      select: e.task_id
  end
end
