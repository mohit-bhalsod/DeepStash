defmodule StashWeb.QRCode do
  @moduledoc """
  Encodes short text (a URL) as a QR code and draws it as SVG.

  Covers what Stash needs and nothing more: byte mode, error correction
  level M, versions 1 to 10 (up to 213 bytes). Follows ISO/IEC 18004.
  """
  import Bitwise

  # Per version: EC codewords per block, and groups of {block count, data codewords per block}.
  @versions %{
    1 => {10, [{1, 16}]},
    2 => {16, [{1, 28}]},
    3 => {26, [{1, 44}]},
    4 => {18, [{2, 32}]},
    5 => {24, [{2, 43}]},
    6 => {16, [{4, 27}]},
    7 => {18, [{4, 31}]},
    8 => {22, [{2, 38}, {2, 39}]},
    9 => {22, [{3, 36}, {2, 37}]},
    10 => {26, [{4, 43}, {1, 44}]}
  }

  @alignment %{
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

  # GF(256) with the QR polynomial x^8 + x^4 + x^3 + x^2 + 1
  @exp Enum.scan(1..254, 1, fn _, acc ->
         x = acc <<< 1
         if x >= 256, do: bxor(x, 0x11D), else: x
       end)
       |> then(&List.to_tuple([1 | &1]))
  @log @exp |> Tuple.to_list() |> Enum.with_index() |> Map.new()

  @quiet_zone 4

  @typedoc "A square of modules; `modules` maps `{x, y}` to `true` for dark."
  @type t :: %{
          size: pos_integer(),
          modules: %{{non_neg_integer(), non_neg_integer()} => boolean()}
        }

  @doc "Encodes `text` as a QR code."
  @spec encode(binary()) :: {:ok, t()} | {:error, :too_long}
  def encode(text) when is_binary(text) do
    with {:ok, version} <- pick_version(byte_size(text)) do
      codewords = text |> data_codewords(version) |> add_error_correction(version)
      {:ok, build(version, codewords)}
    end
  end

  @doc "Draws a QR code as a standalone SVG string, black on white with a quiet zone."
  @spec to_svg(t()) :: String.t()
  def to_svg(%{size: size, modules: modules}) do
    dim = size + 2 * @quiet_zone

    path =
      for {{x, y}, true} <- modules,
          into: "",
          do: "M#{x + @quiet_zone} #{y + @quiet_zone}h1v1h-1z"

    ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 #{dim} #{dim}" ) <>
      ~s(shape-rendering="crispEdges" role="img" aria-label="QR code">) <>
      ~s(<rect width="#{dim}" height="#{dim}" fill="#fff"/>) <>
      ~s(<path d="#{path}" fill="#000"/></svg>)
  end

  ## Data

  defp pick_version(length) do
    case Enum.find(1..10, &(capacity(&1) >= length)) do
      nil -> {:error, :too_long}
      version -> {:ok, version}
    end
  end

  # Bytes that fit, after the mode indicator and character count.
  defp capacity(version), do: div(data_codeword_count(version) * 8 - 4 - count_bits(version), 8)

  defp data_codeword_count(version) do
    {_ec, groups} = Map.fetch!(@versions, version)
    Enum.reduce(groups, 0, fn {blocks, len}, sum -> sum + blocks * len end)
  end

  defp count_bits(version) when version < 10, do: 8
  defp count_bits(_version), do: 16

  defp data_codewords(text, version) do
    total = data_codeword_count(version)
    cc_bits = count_bits(version)
    bits = <<0b0100::4, byte_size(text)::size(cc_bits), text::binary>>
    terminator = min(4, total * 8 - bit_size(bits))
    bits = <<bits::bitstring, 0::size(terminator)>>
    to_byte = rem(8 - rem(bit_size(bits), 8), 8)
    bytes = :binary.bin_to_list(<<bits::bitstring, 0::size(to_byte)>>)
    bytes ++ ([0xEC, 0x11] |> Stream.cycle() |> Enum.take(total - length(bytes)))
  end

  defp add_error_correction(data, version) do
    {ec_len, groups} = Map.fetch!(@versions, version)
    sizes = Enum.flat_map(groups, fn {blocks, len} -> List.duplicate(len, blocks) end)
    {blocks, []} = Enum.map_reduce(sizes, data, &Enum.split(&2, &1))
    generator = generator(ec_len)
    ec_blocks = Enum.map(blocks, &rs_remainder(&1, generator))
    interleave(blocks) ++ interleave(ec_blocks)
  end

  defp interleave(blocks) do
    longest = blocks |> Enum.map(&length/1) |> Enum.max()
    tuples = Enum.map(blocks, &List.to_tuple/1)
    for i <- 0..(longest - 1), t <- tuples, i < tuple_size(t), do: elem(t, i)
  end

  ## Reed-Solomon

  defp gf_mul(0, _), do: 0
  defp gf_mul(_, 0), do: 0
  defp gf_mul(a, b), do: elem(@exp, rem(Map.fetch!(@log, a) + Map.fetch!(@log, b), 255))

  # Coefficients, highest power first, of (x + α^0)(x + α^1)…(x + α^(degree-1)).
  defp generator(degree) do
    Enum.reduce(0..(degree - 1), [1], fn i, poly ->
      root = elem(@exp, i)

      Enum.zip_with(poly ++ [0], [0 | Enum.map(poly, &gf_mul(&1, root))], &bxor/2)
    end)
  end

  defp rs_remainder(data, [1 | gen_tail]) do
    Enum.reduce(data, List.duplicate(0, length(gen_tail)), fn byte, [first | rest] ->
      factor = bxor(byte, first)
      Enum.zip_with(rest ++ [0], gen_tail, fn r, g -> bxor(r, gf_mul(g, factor)) end)
    end)
  end

  ## Matrix

  defp build(version, codewords) do
    size = 17 + 4 * version
    fixed = function_patterns(version, size)
    bits = for <<bit::1 <- :binary.list_to_bin(codewords)>>, do: bit == 1
    # Positions past the last codeword are remainder bits, left light.
    data = Enum.zip(data_positions(size, fixed), Stream.concat(bits, Stream.cycle([false])))

    0..7
    |> Enum.map(fn mask ->
      modules =
        Enum.reduce(data, fixed, fn {{x, y} = pos, bit}, acc ->
          Map.put(acc, pos, bit != mask?(mask, x, y))
        end)
        |> draw_format(size, mask)

      %{size: size, modules: modules}
    end)
    |> Enum.min_by(&penalty/1)
  end

  # Every module that isn't data, with its color. Format areas are reserved
  # here and drawn for real once the mask is known.
  defp function_patterns(version, size) do
    timing =
      for i <- 0..(size - 1), pos <- [{6, i}, {i, 6}], into: %{}, do: {pos, rem(i, 2) == 0}

    finders =
      for {cx, cy} <- [{3, 3}, {size - 4, 3}, {3, size - 4}],
          dy <- -4..4,
          dx <- -4..4,
          x = cx + dx,
          y = cy + dy,
          x in 0..(size - 1) and y in 0..(size - 1),
          into: %{},
          do: {{x, y}, max(abs(dx), abs(dy)) not in [2, 4]}

    positions = Map.fetch!(@alignment, version)
    last = List.last(positions)

    alignment =
      for cx <- positions,
          cy <- positions,
          {cx, cy} not in [{6, 6}, {6, last}, {last, 6}],
          dy <- -2..2,
          dx <- -2..2,
          into: %{},
          do: {{cx + dx, cy + dy}, max(abs(dx), abs(dy)) != 1}

    timing
    |> Map.merge(finders)
    |> Map.merge(alignment)
    |> draw_format(size, 0)
    |> draw_version(version, size)
  end

  # Error correction level M has format bits 00, so the data is just the mask.
  defp draw_format(modules, size, mask) do
    ecc = Enum.reduce(1..10, mask, fn _, r -> bxor(r <<< 1, (r >>> 9) * 0x537) end)
    bits = bxor(mask <<< 10 ||| ecc, 0x5412)
    bit = fn i -> (bits >>> i &&& 1) == 1 end

    near_top_left =
      Enum.map(0..5, &{{8, &1}, bit.(&1)}) ++
        [{{8, 7}, bit.(6)}, {{8, 8}, bit.(7)}, {{7, 8}, bit.(8)}] ++
        Enum.map(9..14, &{{14 - &1, 8}, bit.(&1)})

    split =
      Enum.map(0..7, &{{size - 1 - &1, 8}, bit.(&1)}) ++
        Enum.map(8..14, &{{8, size - 15 + &1}, bit.(&1)}) ++
        [{{8, size - 8}, true}]

    Enum.into(near_top_left ++ split, modules)
  end

  defp draw_version(modules, version, _size) when version < 7, do: modules

  defp draw_version(modules, version, size) do
    ecc = Enum.reduce(1..12, version, fn _, r -> bxor(r <<< 1, (r >>> 11) * 0x1F25) end)
    bits = version <<< 12 ||| ecc

    Enum.reduce(0..17, modules, fn i, acc ->
      dark = (bits >>> i &&& 1) == 1
      a = size - 11 + rem(i, 3)
      b = div(i, 3)
      acc |> Map.put({a, b}, dark) |> Map.put({b, a}, dark)
    end)
  end

  # Data goes in two-module-wide columns from the right, zigzagging up and
  # down, skipping the vertical timing column.
  defp data_positions(size, fixed) do
    columns =
      Enum.map((size - 1)..1//-2, fn right -> if right <= 6, do: right - 1, else: right end)

    for right <- columns,
        vert <- 0..(size - 1),
        j <- 0..1,
        x = right - j,
        y = if((right + 1 &&& 2) == 0, do: size - 1 - vert, else: vert),
        not Map.has_key?(fixed, {x, y}),
        do: {x, y}
  end

  defp mask?(0, x, y), do: rem(x + y, 2) == 0
  defp mask?(1, _x, y), do: rem(y, 2) == 0
  defp mask?(2, x, _y), do: rem(x, 3) == 0
  defp mask?(3, x, y), do: rem(x + y, 3) == 0
  defp mask?(4, x, y), do: rem(div(x, 3) + div(y, 2), 2) == 0
  defp mask?(5, x, y), do: rem(x * y, 2) + rem(x * y, 3) == 0
  defp mask?(6, x, y), do: rem(rem(x * y, 2) + rem(x * y, 3), 2) == 0
  defp mask?(7, x, y), do: rem(rem(x + y, 2) + rem(x * y, 3), 2) == 0

  ## Mask choice: lower penalty scans more reliably

  defp penalty(%{size: size, modules: modules}) do
    range = 0..(size - 1)
    rows = for y <- range, do: for(x <- range, do: Map.fetch!(modules, {x, y}))
    cols = for x <- range, do: for(y <- range, do: Map.fetch!(modules, {x, y}))
    lines = rows ++ cols

    runs = lines |> Enum.map(&run_penalty/1) |> Enum.sum()

    blocks =
      for x <- 0..(size - 2),
          y <- 0..(size - 2),
          c = Map.fetch!(modules, {x, y}),
          c == Map.fetch!(modules, {x + 1, y}),
          c == Map.fetch!(modules, {x, y + 1}),
          c == Map.fetch!(modules, {x + 1, y + 1}),
          reduce: 0,
          do: (acc -> acc + 3)

    finder_like = lines |> Enum.map(&finder_penalty/1) |> Enum.sum()

    dark = Enum.count(modules, fn {_, d} -> d end)
    total = size * size
    balance = div(abs(dark * 20 - total * 10), total) * 10

    runs + blocks + finder_like + balance
  end

  defp run_penalty(line) do
    line
    |> Enum.chunk_by(& &1)
    |> Enum.map(&length/1)
    |> Enum.filter(&(&1 >= 5))
    |> Enum.map(&(&1 - 2))
    |> Enum.sum()
  end

  defp finder_penalty(line) do
    text = "0000" <> Enum.map_join(line, &if(&1, do: "1", else: "0")) <> "0000"
    count = length(:binary.matches(text, ["00001011101", "10111010000"]))
    count * 40
  end
end
