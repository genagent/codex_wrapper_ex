defmodule Codexw.MixProject do
  use Mix.Project

  # Spike: an escript front end for codex_wrapper, built with cheer.
  # Lives in its own Mix project so the library keeps its runtime deps.

  def project do
    [
      app: :codexw,
      version: "0.1.0-dev",
      elixir: "~> 1.19",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      escript: [main_module: Codexw, name: "codexw"],
      elixirc_paths: elixirc_paths(Mix.env())
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:codex_wrapper, path: ".."},
      {:cheer, "~> 0.3"}
    ]
  end
end
