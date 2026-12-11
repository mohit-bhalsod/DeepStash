defmodule StashWeb.Network do
  @moduledoc """
  Works out the address a phone on the same network can open Stash at.
  """
  import Bitwise

  @doc """
  What the phone dialog needs:

    * `:addresses` - LAN IPv4 addresses of this computer, most likely first
    * `:port` - the port Stash is listening on
    * `:problem` - why a phone can't reach Stash, or `nil`
  """
  def phone_access do
    addresses = lan_addresses()

    problem =
      cond do
        not listening_on_network?() -> :loopback_only
        wsl_nat?() -> :wsl_nat
        addresses == [] -> :no_network
        true -> nil
      end

    %{addresses: addresses, port: port(), problem: problem}
  end

  @doc "The address to put in the QR code."
  def phone_url(address, port, key) do
    "http://#{address}:#{port}/?" <> URI.encode_query(%{"key" => key})
  end

  @doc "LAN IPv4 addresses of this computer, as strings."
  def lan_addresses do
    case config(:addresses) do
      nil ->
        case :inet.getifaddrs() do
          {:ok, interfaces} -> pick_addresses(interfaces)
          {:error, _} -> []
        end

      addresses ->
        addresses
    end
  end

  @doc false
  # Private IPv4 addresses on interfaces that are up, skipping loopback and
  # container bridges. Home networks (192.168.x.x) first.
  def pick_addresses(interfaces) do
    interfaces
    |> Enum.reject(fn {name, _opts} -> virtual?(to_string(name)) end)
    |> Enum.filter(fn {_name, opts} ->
      flags = Keyword.get(opts, :flags, [])
      :up in flags and :loopback not in flags
    end)
    |> Enum.flat_map(fn {_name, opts} ->
      for {:addr, {_, _, _, _} = ip} <- opts, private?(ip), do: ip
    end)
    |> Enum.uniq()
    |> Enum.sort_by(&rank/1)
    |> Enum.map(&(&1 |> :inet.ntoa() |> to_string()))
  end

  defp virtual?(name),
    do: String.starts_with?(name, ["docker", "br-", "veth", "virbr", "vmnet", "vboxnet", "cni"])

  defp private?({192, 168, _, _}), do: true
  defp private?({10, _, _, _}), do: true
  defp private?({172, b, _, _}), do: (b &&& 0xF0) == 16
  defp private?(_), do: false

  defp rank({192, 168, _, _}), do: 0
  defp rank({10, _, _, _}), do: 1
  defp rank(_), do: 2

  @doc "The port Stash is listening on."
  def port do
    case StashWeb.Endpoint.server_info(:http) do
      {:ok, {_ip, port}} -> port
      _ -> StashWeb.Endpoint.config(:http)[:port] || 4000
    end
  end

  # Bound to 127.0.0.1 or ::1, other devices can't connect at all.
  defp listening_on_network? do
    case StashWeb.Endpoint.config(:http)[:ip] do
      {127, _, _, _} -> false
      {0, 0, 0, 0, 0, 0, 0, 1} -> false
      _ -> true
    end
  end

  @doc """
  True when running in WSL 2 with its default NAT networking, where this
  computer's addresses are internal to Windows and phones can't reach them.
  """
  def wsl_nat? do
    case config(:wsl_nat) do
      nil -> cached(:wsl_nat, &detect_wsl_nat/0)
      value -> value
    end
  end

  defp detect_wsl_nat do
    wsl2? =
      case File.read("/proc/sys/kernel/osrelease") do
        {:ok, release} -> release =~ ~r/microsoft/i and release =~ ~r/WSL2/i
        {:error, _} -> false
      end

    wsl2? and wsl_networking_mode() == "nat"
  end

  defp wsl_networking_mode do
    with path when is_binary(path) <- System.find_executable("wslinfo"),
         {out, 0} <- System.cmd(path, ["--networking-mode"], stderr_to_stdout: true) do
      out |> String.trim() |> String.downcase()
    else
      # wslinfo came with mirrored networking; without it, it's NAT.
      _ -> "nat"
    end
  rescue
    _ -> "nat"
  end

  defp cached(name, fun) do
    key = {__MODULE__, name}

    case :persistent_term.get(key, :unset) do
      :unset ->
        value = fun.()
        :persistent_term.put(key, value)
        value

      value ->
        value
    end
  end

  defp config(key), do: :stash |> Application.get_env(__MODULE__, []) |> Keyword.get(key)
end
