defmodule Codexw.Sessions do
  @moduledoc """
  Resolve a session reference: a full thread id, a unique id prefix, or
  `latest` (newest rollout; with `here: cwd`, newest whose
  `session_meta.cwd` is that directory).
  """

  alias CodexWrapper.History
  alias CodexWrapper.History.SessionSummary

  # How many recent rollouts to open when looking for one in a directory.
  @scan 50

  @spec resolve(History.t(), String.t() | nil, String.t() | nil) ::
          {:ok, SessionSummary.t()} | {:error, term()}
  def resolve(history, ref, here) when ref in [nil, "latest", "last"] do
    with {:ok, sessions} <- History.list_sessions(history, limit: @scan) do
      case Enum.find(sessions, &(here == nil or cwd(&1) == here)) do
        nil -> {:error, {:no_session, here || History.root(history)}}
        summary -> {:ok, summary}
      end
    end
  end

  def resolve(history, ref, _here) do
    case History.find_session(history, ref) do
      {:ok, summary} -> {:ok, summary}
      {:error, :not_found} -> by_prefix(history, ref)
      {:error, _} = err -> err
    end
  end

  defp by_prefix(history, ref) do
    with {:ok, sessions} <- History.list_sessions(history, archived: :all) do
      case Enum.filter(sessions, &String.starts_with?(&1.id, ref)) do
        [one] -> {:ok, one}
        [] -> {:error, {:not_found, ref}}
        many -> {:error, {:ambiguous, ref, Enum.map(many, & &1.id)}}
      end
    end
  end

  @doc "The `cwd` recorded in a rollout's `session_meta`, or nil."
  @spec cwd(SessionSummary.t()) :: String.t() | nil
  def cwd(%SessionSummary{compressed?: true}), do: nil

  def cwd(%SessionSummary{path: path}) do
    path
    |> History.stream_entries()
    |> Enum.take(8)
    |> Enum.find_value(fn
      %{type: "session_meta", payload: %{"cwd" => cwd}} -> cwd
      _ -> nil
    end)
  rescue
    _ -> nil
  end
end
