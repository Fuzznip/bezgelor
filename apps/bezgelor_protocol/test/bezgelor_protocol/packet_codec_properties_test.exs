defmodule BezgelorProtocol.PacketCodecPropertiesTest do
  @moduledoc """
  Round-trip properties of `PacketWriter` and `PacketReader`.

  Fields are drawn at random and written back to back, so each one starts at an
  arbitrary bit offset. Two things are checked: the reader returns what was
  written, and the writer's bytes equal a reference packing built here (a
  round-trip alone would accept a mistake the two sides share).
  """
  use ExUnit.Case, async: true
  use ExUnitProperties

  @moduletag :no_client_data

  import Bitwise

  alias BezgelorProtocol.{PacketReader, PacketWriter}

  # Strings carry a 7 bit length, or a 15 bit one past 127.
  @max_length 0x7FFF

  describe "bit fields" do
    test "every width from 1 to 64 round-trips at every bit offset" do
      for width <- 1..64, offset <- 0..7 do
        ones = (1 <<< width) - 1

        for value <- [0, 1, ones, 1 <<< (width - 1), div(ones, 3)] do
          prefix = if offset == 0, do: [], else: [{:bits, offset, (1 <<< offset) - 1}]
          assert_round_trip(prefix ++ [{:bits, width, value}, {:bits, 8, 0xA5}])
        end
      end
    end

    property "a value wider than its field keeps the low bits only" do
      check all(
              width <- integer(1..64),
              value <- uint(80),
              next <- uint(8)
            ) do
        reader =
          PacketWriter.new()
          |> PacketWriter.write_bits(value, width)
          |> PacketWriter.write_byte(next)
          |> PacketWriter.to_binary()
          |> PacketReader.new()

        assert {:ok, low, reader} = PacketReader.read_bits(reader, width)
        assert low == (value &&& (1 <<< width) - 1)
        assert {:ok, ^next, _reader} = PacketReader.read_byte(reader)
      end
    end
  end

  describe "mixed fields" do
    property "any sequence of fields round-trips and packs as the reference does" do
      check all(fields <- list_of(field(), max_length: 24), max_runs: 300) do
        assert_round_trip(fields)
      end
    end

    property "reading past the end of a truncated packet is :eof" do
      check all(
              width <- integer(1..64),
              offset <- integer(0..7),
              value <- uint(64)
            ) do
        writer = PacketWriter.new()
        writer = if offset == 0, do: writer, else: PacketWriter.write_bits(writer, 0, offset)
        data = writer |> PacketWriter.write_bits(value, width) |> PacketWriter.to_binary()
        short = binary_part(data, 0, byte_size(data) - 1)

        reader = PacketReader.new(short)

        result =
          if offset == 0 do
            PacketReader.read_bits(reader, width)
          else
            with {:ok, _, reader} <- PacketReader.read_bits(reader, offset),
                 do: PacketReader.read_bits(reader, width)
          end

        assert result == {:error, :eof}
      end
    end
  end

  describe "strings" do
    property "strings round-trip around the 7 and 15 bit length boundary" do
      check all(
              offset <- integer(1..7),
              length <- one_of([integer(0..2), integer(126..130), integer(0..600)]),
              max_runs: 60
            ) do
        ascii = String.duplicate("a", length)
        # One UTF-16 code unit each, none of them ASCII.
        wide = String.duplicate("é", length)

        assert_round_trip([
          {:bits, offset, 1},
          {:string, ascii},
          {:wide_string, wide},
          {:uint32, 7}
        ])
      end
    end

    test "the longest strings the 15 bit length allows round-trip" do
      longest = String.duplicate("x", @max_length)

      assert_round_trip([
        {:bits, 3, 5},
        {:string, longest},
        {:wide_string, longest},
        {:uint16, 0xBEEF}
      ])
    end

    property "the null-terminated string with a uint16 length reads what was written" do
      check all(offset <- integer(0..7), string <- unicode_string(), next <- uint(32)) do
        utf16 = utf16(string <> <<0>>)
        writer = PacketWriter.new()
        writer = if offset == 0, do: writer, else: PacketWriter.write_bits(writer, 0, offset)

        reader =
          writer
          |> PacketWriter.write_uint16(div(byte_size(utf16), 2))
          |> PacketWriter.write_bytes(utf16)
          |> PacketWriter.write_uint32(next)
          |> PacketWriter.to_binary()
          |> PacketReader.new()

        reader = skip(reader, offset)
        assert {:ok, ^string, reader} = PacketReader.read_wide_string_fixed(reader)
        assert {:ok, ^next, _reader} = PacketReader.read_uint32(reader)
      end
    end
  end

  defp assert_round_trip(fields) do
    data = fields |> Enum.reduce(PacketWriter.new(), &write/2) |> PacketWriter.to_binary()
    assert data == reference(fields)

    Enum.reduce(fields, PacketReader.new(data), fn field, reader ->
      {value, reader} = read(field, reader)

      assert value === expected(field),
             "#{inspect(field, limit: 8)} read back as #{inspect(value, limit: 8)}"

      reader
    end)
  end

  # -- generators ---------------------------------------------------------------

  defp field do
    one_of([
      bind(integer(1..64), fn width -> map(uint(width), &{:bits, width, &1}) end),
      map(uint(8), &{:byte, &1}),
      map(uint(16), &{:uint16, &1}),
      map(uint(32), &{:uint32, &1}),
      map(integer(-0x80000000..0x7FFFFFFF), &{:int32, &1}),
      map(uint(64), &{:uint64, &1}),
      # Unit and character GUIDs travel as 32 or 64 bit fields.
      map(uint(32), &{:uint32_bits, &1}),
      map(uint(64), &{:uint64_bits, &1}),
      map(float32(), &{:float32, &1}),
      map(float32(), &{:float32_bits, &1}),
      map({float32(), float32(), float32()}, &{:vector3, &1}),
      map(binary(max_length: 20), &{:bytes, &1}),
      map(binary(max_length: 200), &{:string, &1}),
      map(unicode_string(), &{:wide_string, &1}),
      map(unicode_string(), &{:wide_string_legacy, &1})
    ])
  end

  # Uniform over the whole range, plus the ends, whatever StreamData's size is.
  defp uint(width) do
    ones = (1 <<< width) - 1

    one_of([
      member_of([0, 1, ones, 1 <<< (width - 1)]),
      map(binary(length: 10), &(low_bits(&1) &&& ones))
    ])
  end

  defp low_bits(<<value::80>>), do: value

  # Every finite float32 bit pattern (Elixir floats have no NaN or infinity).
  defp float32 do
    uint(32)
    |> filter(fn bits -> (bits >>> 23 &&& 0xFF) != 0xFF end)
    |> map(fn bits ->
      <<value::little-float-32>> = <<bits::little-32>>
      value
    end)
  end

  # Includes characters outside the basic plane (two UTF-16 code units) and
  # combining marks (several code points in one grapheme).
  defp unicode_string do
    codepoint =
      one_of([
        integer(0x20..0x7E),
        integer(0xA0..0x17F),
        integer(0x300..0x36F),
        integer(0x1F300..0x1F5FF)
      ])

    map(list_of(codepoint, max_length: 40), &List.to_string/1)
  end

  # -- write, read, and the reference packing -----------------------------------

  defp write({:bits, width, value}, writer), do: PacketWriter.write_bits(writer, value, width)
  defp write({:byte, v}, writer), do: PacketWriter.write_byte(writer, v)
  defp write({:uint16, v}, writer), do: PacketWriter.write_uint16(writer, v)
  defp write({:uint32, v}, writer), do: PacketWriter.write_uint32(writer, v)
  defp write({:int32, v}, writer), do: PacketWriter.write_int32(writer, v)
  defp write({:uint64, v}, writer), do: PacketWriter.write_uint64(writer, v)
  defp write({:uint32_bits, v}, writer), do: PacketWriter.write_uint32_bits(writer, v)
  defp write({:uint64_bits, v}, writer), do: PacketWriter.write_uint64_bits(writer, v)
  defp write({:float32, v}, writer), do: PacketWriter.write_float32(writer, v)
  defp write({:float32_bits, v}, writer), do: PacketWriter.write_float32_bits(writer, v)
  defp write({:vector3, v}, writer), do: PacketWriter.write_vector3(writer, v)
  defp write({:bytes, v}, writer), do: PacketWriter.write_bytes(writer, v)
  defp write({:string, v}, writer), do: PacketWriter.write_string(writer, v)
  defp write({:wide_string, v}, writer), do: PacketWriter.write_wide_string(writer, v)

  defp write({:wide_string_legacy, v}, writer),
    do: PacketWriter.write_wide_string_legacy(writer, v)

  defp read({:bits, width, _}, reader), do: ok(PacketReader.read_bits(reader, width))
  defp read({:byte, _}, reader), do: ok(PacketReader.read_byte(reader))
  defp read({:uint16, _}, reader), do: ok(PacketReader.read_uint16(reader))

  defp read({type, _}, reader) when type in [:uint32, :uint32_bits],
    do: ok(PacketReader.read_uint32(reader))

  defp read({type, _}, reader) when type in [:uint64, :uint64_bits],
    do: ok(PacketReader.read_uint64(reader))

  defp read({type, _}, reader) when type in [:float32, :float32_bits],
    do: ok(PacketReader.read_float32(reader))

  defp read({:bytes, v}, reader), do: ok(PacketReader.read_bytes(reader, byte_size(v)))
  defp read({:string, _}, reader), do: ok(PacketReader.read_string(reader))
  defp read({:wide_string, _}, reader), do: ok(PacketReader.read_wide_string(reader))

  defp read({:wide_string_legacy, _}, reader),
    do: ok(PacketReader.read_wide_string_legacy(reader))

  # There is no read_int32: the 32 bits are reinterpreted.
  defp read({:int32, _}, reader) do
    {unsigned, reader} = ok(PacketReader.read_uint32(reader))
    <<signed::signed-32>> = <<unsigned::32>>
    {signed, reader}
  end

  defp read({:vector3, _}, reader) do
    {x, reader} = ok(PacketReader.read_float32(reader))
    {y, reader} = ok(PacketReader.read_float32(reader))
    {z, reader} = ok(PacketReader.read_float32(reader))
    {{x, y, z}, reader}
  end

  defp ok({:ok, value, reader}), do: {value, reader}

  defp skip(reader, 0), do: reader
  defp skip(reader, bits), do: elem(ok(PacketReader.read_bits(reader, bits)), 1)

  defp expected({:bits, _width, value}), do: value
  defp expected({_type, value}), do: value

  # Fields are packed from the least significant bit up, with no alignment, and
  # the last byte is padded with zeros: one little-endian integer.
  defp reference(fields) do
    {packed, size} =
      fields
      |> Enum.flat_map(&parts/1)
      |> Enum.reduce({0, 0}, fn {width, value}, {packed, offset} ->
        {packed ||| value <<< offset, offset + width}
      end)

    bytes = div(size + 7, 8)
    <<packed::little-size(bytes)-unit(8)>>
  end

  defp parts({:bits, width, value}), do: [{width, value}]
  defp parts({:byte, v}), do: [{8, v}]
  defp parts({:uint16, v}), do: [{16, v}]
  defp parts({type, v}) when type in [:uint32, :uint32_bits], do: [{32, v}]
  defp parts({:int32, v}), do: [{32, v &&& 0xFFFFFFFF}]
  defp parts({type, v}) when type in [:uint64, :uint64_bits], do: [{64, v}]
  defp parts({type, v}) when type in [:float32, :float32_bits], do: [{32, float_bits(v)}]
  defp parts({:vector3, {x, y, z}}), do: Enum.map([x, y, z], &{32, float_bits(&1)})
  defp parts({:bytes, v}), do: byte_parts(v)
  defp parts({:string, v}), do: length_parts(byte_size(v)) ++ byte_parts(v)

  # Wide strings count UTF-16 code units, not characters.
  defp parts({:wide_string, v}),
    do: length_parts(div(byte_size(utf16(v)), 2)) ++ byte_parts(utf16(v))

  defp parts({:wide_string_legacy, v}),
    do: [{32, div(byte_size(utf16(v)), 2)} | byte_parts(utf16(v))]

  defp length_parts(length) when length <= 0x7F, do: [{1, 0}, {7, length}]
  defp length_parts(length) when length <= @max_length, do: [{1, 1}, {15, length}]

  defp byte_parts(binary), do: for(<<byte <- binary>>, do: {8, byte})

  defp float_bits(value) do
    <<bits::little-32>> = <<value::little-float-32>>
    bits
  end

  defp utf16(string), do: :unicode.characters_to_binary(string, :utf8, {:utf16, :little})
end
