defmodule Stash.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      StashWeb.Telemetry,
      Stash.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:stash, :ecto_repos), skip: skip_migrations?()},
      {DNSCluster, query: Application.get_env(:stash, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Stash.PubSub},
      # Background jobs: fetching links, extracting text, downloading media
      {Oban, Application.fetch_env!(:stash, Oban)},
      # Queue work for items saved before a feature existed (e.g. text extraction)
      {Task,
       fn ->
         if Application.get_env(:stash, :backfill_on_start, true), do: Stash.Items.backfill()
       end},
      # Start to serve requests, typically the last entry
      StashWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Stash.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    StashWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
