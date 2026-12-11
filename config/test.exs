import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :stash, Stash.Repo,
  database: Path.expand("../stash_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
# (No server runs; the all-interfaces ip only matters to the phone dialog.)
config :stash, StashWeb.Endpoint,
  http: [ip: {0, 0, 0, 0}, port: 4002],
  secret_key_base: "jyTWCXqXN87J6WEU557yzI0vbGALyId0c6luUyCwzu/PFAVhayfweFQVOopKoYJo",
  server: false

# Keep test files out of the real vault
config :stash, :vault_dir, Path.expand("../tmp/test_vault", __DIR__)

# A fixed network address for the phone dialog, whatever machine runs the tests
config :stash, StashWeb.Network, addresses: ["192.168.1.20", "10.0.0.5"], wsl_nat: false

# Run background jobs inline, in the calling process
config :stash, Oban, testing: :inline
config :stash, :backfill_on_start, false

# Fetch link metadata against Req.Test stubs instead of the network
config :stash, Stash.Links, req_options: [plug: {Req.Test, Stash.Links}, retry: false]
config :stash, Stash.Extract, req_options: [plug: {Req.Test, Stash.Extract}, retry: false]

# Stand-ins for yt-dlp, pdftotext and tesseract (see test/support/bin)
config :stash, Stash.Tools,
  paths: [
    yt_dlp: Path.expand("../test/support/bin/yt-dlp", __DIR__),
    pdftotext: Path.expand("../test/support/bin/pdftotext", __DIR__),
    tesseract: Path.expand("../test/support/bin/tesseract", __DIR__)
  ]

# In test we don't send emails
config :stash, Stash.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
