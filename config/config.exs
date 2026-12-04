# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :stash,
  ecto_repos: [Stash.Repo],
  generators: [timestamp_type: :utc_datetime]

# Where saved files are copied to. Override with STASH_VAULT_DIR (see runtime.exs).
config :stash, :vault_dir, Path.expand("../vault", __DIR__)

# Background jobs, stored in the same SQLite database.
#   default: fetching link details
#   extract: reading text out of PDFs, Office files and images
#   media:   checking links for video and downloading it (one at a time)
config :stash, Oban,
  engine: Oban.Engines.Lite,
  repo: Stash.Repo,
  queues: [default: 5, extract: 2, media: 1],
  plugins: [{Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60}]

# External programs. Each may be a name on PATH or a full path.
config :stash, Stash.Tools,
  paths: [yt_dlp: "yt-dlp", pdftotext: "pdftotext", tesseract: "tesseract"]

# Configure the endpoint
config :stash, StashWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: StashWeb.ErrorHTML, json: StashWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Stash.PubSub,
  live_view: [signing_salt: "VYguM1XV"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :stash, Stash.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  stash: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  stash: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
