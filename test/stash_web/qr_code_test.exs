defmodule StashWeb.QRCodeTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias StashWeb.QRCode

  # A deliberately separate reader, written from the spec: it reads the
  # format bits, unmasks, walks the data area, checks every block's
  # Reed-Solomon syndromes and decodes the bytes.

  @blocks %{
    1 => {10, [16]},
    2 => {16, [28]},
    3 => {26, [44]},
    4 => {18, [32, 32]},
    5 => {24, [43, 43]},
    6 => {16, [27, 27, 27, 27]},
    7 => {18, [31, 31, 31, 31]},
    8 => {22, [38, 38, 39, 39]},
    9 => {22, [36, 36, 36, 37, 37]},
    10 => {26, [43, 43, 43, 43, 44]}
  }

  @align %{
    1 => [],
    2 => [6, 18],
    3 => [6, 22],
    4 => [6, 26],
    5 => [6, 30],
    6 => [6, 34],
    7 => [6, 22, 38],
    8 => [6, 24, 42],
    9 => [6, 26, 46],
    10 => [6, 28, 50]
  }

  for text <- [
        "HELLO WORLD",
        "http://192.168.1.20:4000/?key=Xy3_kLm9-QrS7tUv1wZa2bCd4eFg",
        "http://10.0.0.5:4000/?" <> String.duplicate("k", 120),
        String.duplicate("a", 213)
      ] do
    test "round-trips #{byte_size(text)} bytes" do
      assert {:ok, qr} = QRCode.encode(unquote(text))
      assert read(qr) == unquote(text)
    end
  end

  test "refuses text that doesn't fit version 10" do
    assert QRCode.encode(String.duplicate("a", 214)) == {:error, :too_long}
  end

  test "draws SVG with a white background and a quiet zone" do
    {:ok, qr} = QRCode.encode("hi")
    svg = QRCode.to_svg(qr)
    assert svg =~ ~s(viewBox="0 0 29 29")
    assert svg =~ ~s(fill="#fff")
    assert svg =~ "M4 4h1v1h-1z"
  end

  ## Reader

  defp read(%{size: size, modules: modules}) do
    version = div(size - 17, 4)
    dark? = fn x, y -> Map.fetch!(modules, {x, y}) end

    # Format: bits 14..0 run down column 8 then left along row 8 (spec figure 25)
    format_positions =
      Enum.map(0..5, &{8, &1}) ++
        [{8, 7}, {8, 8}, {7, 8}] ++ Enum.map(9..14, &{14 - &1, 8})

    format =
      format_positions
      |> Enum.with_index()
      |> Enum.reduce(0, fn {{x, y}, i}, acc ->
        if dark?.(x, y), do: acc ||| 1 <<< i, else: acc
      end)
      |> bxor(0x5412)

    # BCH check: the 15-bit word must be a multiple of the generator
    assert poly_mod(format, 0x537) == 0
    # Error correction level M
    assert format >>> 13 == 0b00
    mask = format >>> 10 &&& 0b111

    reserved = reserved(version, size)

    bits =
      for {x, y} <- walk(size), not MapSet.member?(reserved, {x, y}) do
        dark?.(x, y) != masked?(mask, y, x)
      end

    {ec_len, data_lens} = Map.fetch!(@blocks, version)
    total = Enum.sum(data_lens) + ec_len * length(data_lens)

    codewords =
      bits
      |> Enum.take(total * 8)
      |> Enum.chunk_every(8)
      |> Enum.map(fn byte -> Enum.reduce(byte, 0, &(&2 * 2 + if(&1, do: 1, else: 0))) end)

    {data_part, ec_part} = Enum.split(codewords, Enum.sum(data_lens))
    data_blocks = deinterleave(data_part, data_lens)
    ec_blocks = deinterleave(ec_part, List.duplicate(ec_len, length(data_lens)))

    for {data, ec} <- Enum.zip(data_blocks, ec_blocks) do
      assert syndromes(data ++ ec, ec_len) == List.duplicate(0, ec_len)
    end

    stream = data_blocks |> List.flatten() |> :binary.list_to_bin()
    count_bits = if version < 10, do: 8, else: 16
    <<0b0100::4, count::size(^count_bits), rest::bitstring>> = stream
    <<text::binary-size(^count), _::bitstring>> = rest
    text
  end

  defp reserved(version, size) do
    finder_corner = fn x0, y0 -> for x <- x0..(x0 + 7), y <- y0..(y0 + 7), do: {x, y} end

    finders =
      finder_corner.(0, 0) ++ finder_corner.(size - 8, 0) ++ finder_corner.(0, size - 8)

    timing = for i <- 0..(size - 1), pos <- [{6, i}, {i, 6}], do: pos
    positions = Map.fetch!(@align, version)
    last = List.last(positions)

    alignment =
      for cx <- positions,
          cy <- positions,
          {cx, cy} not in [{6, 6}, {6, last}, {last, 6}],
          dx <- -2..2,
          dy <- -2..2,
          do: {cx + dx, cy + dy}

    format =
      for(i <- 0..8, pos <- [{8, i}, {i, 8}], do: pos) ++
        for(i <- 0..7, pos <- [{size - 1 - i, 8}, {8, size - 1 - i}], do: pos)

    version_info =
      if version >= 7,
        do: for(a <- (size - 11)..(size - 9), b <- 0..5, pos <- [{a, b}, {b, a}], do: pos),
        else: []

    MapSet.new(finders ++ timing ++ alignment ++ format ++ version_info)
  end

  # Pairs of columns from the right, alternating up and down, column 6 skipped.
  defp walk(size) do
    pairs =
      Stream.iterate(size - 1, &(&1 - 2))
      |> Stream.map(&if(&1 <= 6, do: &1 - 1, else: &1))
      |> Enum.take_while(&(&1 >= 1))

    pairs
    |> Enum.with_index()
    |> Enum.flat_map(fn {right, n} ->
      rows = if rem(n, 2) == 0, do: (size - 1)..0//-1, else: 0..(size - 1)
      for y <- rows, x <- [right, right - 1], do: {x, y}
    end)
  end

  # Spec table 10, with i = row and j = column.
  defp masked?(0, i, j), do: rem(i + j, 2) == 0
  defp masked?(1, i, _j), do: rem(i, 2) == 0
  defp masked?(2, _i, j), do: rem(j, 3) == 0
  defp masked?(3, i, j), do: rem(i + j, 3) == 0
  defp masked?(4, i, j), do: rem(div(i, 2) + div(j, 3), 2) == 0
  defp masked?(5, i, j), do: rem(i * j, 2) + rem(i * j, 3) == 0
  defp masked?(6, i, j), do: rem(rem(i * j, 2) + rem(i * j, 3), 2) == 0
  defp masked?(7, i, j), do: rem(rem(i + j, 2) + rem(i * j, 3), 2) == 0

  defp deinterleave(codewords, lens) do
    longest = Enum.max(lens)

    order =
      for i <- 0..(longest - 1), {len, b} <- Enum.with_index(lens), i < len, do: {b, i}

    order
    |> Enum.zip(codewords)
    |> Enum.group_by(fn {{b, _}, _} -> b end, fn {{_, i}, cw} -> {i, cw} end)
    |> Enum.sort()
    |> Enum.map(fn {_b, cws} -> cws |> Enum.sort() |> Enum.map(&elem(&1, 1)) end)
  end

  # A valid codeword evaluates to zero at α^0 … α^(ec_len-1).
  defp syndromes(codeword, ec_len) do
    for k <- 0..(ec_len - 1) do
      alpha_k = gf_pow(2, k)
      Enum.reduce(codeword, 0, fn c, acc -> bxor(gf_mul(acc, alpha_k), c) end)
    end
  end

  defp gf_pow(_x, 0), do: 1
  defp gf_pow(x, n), do: gf_mul(x, gf_pow(x, n - 1))

  # Shift-and-add multiplication in GF(256) mod 0x11D, no tables.
  defp gf_mul(a, b) do
    {product, _, _} =
      Enum.reduce(1..8, {0, a, b}, fn _, {p, a, b} ->
        p = if (b &&& 1) == 1, do: bxor(p, a), else: p
        a = a <<< 1
        a = if a >= 256, do: bxor(a, 0x11D), else: a
        {p, a, b >>> 1}
      end)

    product
  end

  defp poly_mod(value, generator) do
    gen_degree = bit_length(generator) - 1

    Enum.reduce_while(Stream.cycle([nil]), value, fn _, v ->
      degree = bit_length(v) - 1

      if degree < gen_degree,
        do: {:halt, v},
        else: {:cont, bxor(v, generator <<< (degree - gen_degree))}
    end)
  end

  defp bit_length(0), do: 0
  defp bit_length(n), do: 1 + bit_length(n >>> 1)
end
