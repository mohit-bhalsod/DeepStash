defmodule StashWeb.NetworkTest do
  use ExUnit.Case, async: true

  alias StashWeb.Network

  test "picks private addresses on real interfaces, home networks first" do
    interfaces = [
      {~c"lo", [flags: [:up, :loopback], addr: {127, 0, 0, 1}]},
      {~c"docker0", [flags: [:up], addr: {172, 17, 0, 1}]},
      {~c"eth0", [flags: [:up], addr: {10, 0, 0, 5}, addr: {0, 0, 0, 0, 0, 0, 0, 1}]},
      {~c"wlan0", [flags: [:up], addr: {192, 168, 1, 20}]},
      {~c"tun0", [flags: [:up], addr: {100, 64, 0, 3}]},
      {~c"eth1", [flags: [], addr: {192, 168, 9, 9}]}
    ]

    assert Network.pick_addresses(interfaces) == ["192.168.1.20", "10.0.0.5"]
  end

  test "puts the key in the phone URL" do
    assert Network.phone_url("192.168.1.20", 4000, "a+b") == "http://192.168.1.20:4000/?key=a%2Bb"
  end
end
