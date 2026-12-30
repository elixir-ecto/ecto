defmodule Ecto.UUIDTest do
  use ExUnit.Case, async: true
  doctest Ecto.UUID

  @test_uuid "601d74e4-a8d3-4b6e-8365-eddb4c893327"
  @test_uuid_upper_case "601D74E4-A8D3-4B6E-8365-EDDB4C893327"
  @test_uuid_invalid_characters "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
  @test_uuid_invalid_format "xxxxxxxx-xxxx"
  @test_uuid_null "00000000-0000-0000-0000-000000000000"
  @test_uuid_binary <<0x60, 0x1D, 0x74, 0xE4, 0xA8, 0xD3, 0x4B, 0x6E, 0x83, 0x65, 0xED, 0xDB,
                      0x4C, 0x89, 0x33, 0x27>>

  test "cast" do
    assert Ecto.UUID.cast(@test_uuid) == {:ok, @test_uuid}
    assert Ecto.UUID.cast(@test_uuid_binary) == {:ok, @test_uuid}
    assert Ecto.UUID.cast(@test_uuid_upper_case) == {:ok, String.downcase(@test_uuid_upper_case)}
    assert Ecto.UUID.cast(@test_uuid_invalid_characters) == :error
    assert Ecto.UUID.cast(@test_uuid_null) == {:ok, @test_uuid_null}
    assert Ecto.UUID.cast(nil) == :error
  end

  test "cast!" do
    assert Ecto.UUID.cast!(@test_uuid) == @test_uuid

    assert_raise Ecto.CastError, "cannot cast nil to Ecto.UUID", fn ->
      assert Ecto.UUID.cast!(nil)
    end
  end

  test "load" do
    assert Ecto.UUID.load(@test_uuid_binary) == {:ok, @test_uuid}
    assert Ecto.UUID.load("") == :error

    assert_raise ArgumentError, ~r"trying to load string UUID as Ecto.UUID:", fn ->
      Ecto.UUID.load(@test_uuid)
    end
  end

  test "load!" do
    assert Ecto.UUID.load!(@test_uuid_binary) == @test_uuid

    assert_raise ArgumentError, ~r"cannot load given binary as UUID:", fn ->
      Ecto.UUID.load!(@test_uuid_invalid_format)
    end
  end

  test "dump" do
    assert Ecto.UUID.dump(@test_uuid) == {:ok, @test_uuid_binary}
    assert Ecto.UUID.dump(@test_uuid_binary) == :error
  end

  test "dump!" do
    assert Ecto.UUID.dump!(@test_uuid) == @test_uuid_binary

    assert_raise ArgumentError, ~r"cannot dump given UUID to binary:", fn ->
      Ecto.UUID.dump!(@test_uuid_binary)
    end

    assert_raise ArgumentError, ~r"cannot dump given UUID to binary:", fn ->
      Ecto.UUID.dump!(@test_uuid_invalid_characters)
    end
  end

  test "bingenerate returns 16-byte binary with correct v4 version and variant bits" do
    assert <<_::48, 4::4, _::12, 2::2, _::62>> = Ecto.UUID.bingenerate()
  end

  test "bingenerate v7 returns 16-byte binary with correct version and variant bits" do
    assert <<_::48, 7::4, _::12, 2::2, _::62>> = Ecto.UUID.bingenerate(version: 7)
  end

  test "bingenerate v7 with precision: :monotonic returns correct version and variant bits" do
    assert <<_::48, 7::4, _::12, 2::2, _::62>> =
             Ecto.UUID.bingenerate(version: 7, precision: :monotonic)
  end

  test "generate with invalid version raises an ArgumentError" do
    assert_raise ArgumentError, ~r/unsupported UUID version/, fn ->
      Ecto.UUID.generate(version: 99)
    end
  end

  test "generate returns valid uuid_v4" do
    assert <<_::64, ?-, _::32, ?-, ?4, _::24, ?-, _::32, ?-, _::96>> = Ecto.UUID.generate()
  end

  test "generate v4 returns valid uuid_v4" do
    assert <<_::64, ?-, _::32, ?-, ?4, _::24, ?-, _::32, ?-, _::96>> =
             Ecto.UUID.generate(version: 4)
  end

  test "generate v4 with precision raises an ArgumentError" do
    assert_raise ArgumentError, ~r/unsupported options for v4/, fn ->
      Ecto.UUID.generate(precision: :millisecond)
    end

    assert_raise ArgumentError, ~r/unsupported options for v4/, fn ->
      Ecto.UUID.generate(version: 4, precision: :monotonic)
    end
  end

  test "generate v7 returns valid uuid_v7" do
    assert <<_::64, ?-, _::32, ?-, ?7, _::24, ?-, _::32, ?-, _::96>> =
             Ecto.UUID.generate(version: 7)
  end

  test "generate v7 returns valid uuid_v7 with precision: :millisecond" do
    assert <<_::64, ?-, _::32, ?-, ?7, _::24, ?-, _::32, ?-, _::96>> =
             Ecto.UUID.generate(version: 7, precision: :millisecond)
  end

  test "generate v7 maintains time-based sortability across milliseconds" do
    uuid1 = Ecto.UUID.generate(version: 7)
    Process.sleep(1)
    uuid2 = Ecto.UUID.generate(version: 7)
    assert uuid1 < uuid2
  end

  test "generate v7 with precision: :monotonic maintains sortability" do
    uuids =
      for _ <- 0..20_000,
          do: Ecto.UUID.generate(version: 7, precision: :monotonic)

    assert uuids == Enum.sort(uuids)
  end

  test "bingenerate v7 with precision: :monotonic strictly increases timestamp and sub-millisecond bits" do
    prefixes =
      for _ <- 1..20_000 do
        <<milliseconds::48, 7::4, clock_precision::12, _::64>> =
          Ecto.UUID.bingenerate(version: 7, precision: :monotonic)

        {milliseconds, clock_precision}
      end

    for [{ms1, cp1}, {ms2, cp2}] <- Enum.chunk_every(prefixes, 2, 1, :discard) do
      assert {ms1, cp1} < {ms2, cp2}
    end
  end

  test "bingenerate v7 with precision: :monotonic is strictly monotonic across concurrent callers" do
    results =
      1..8
      |> Enum.map(fn _ ->
        Task.async(fn ->
          for _ <- 1..2_000 do
            <<milliseconds::48, 7::4, clock_precision::12, _::64>> =
              Ecto.UUID.bingenerate(version: 7, precision: :monotonic)

            {milliseconds, clock_precision}
          end
        end)
      end)
      |> Task.await_many()

    for prefixes <- results do
      for [{ms1, cp1}, {ms2, cp2}] <- Enum.chunk_every(prefixes, 2, 1, :discard) do
        assert {ms1, cp1} < {ms2, cp2}
      end
    end

    all_prefixes = List.flatten(results)
    assert MapSet.size(MapSet.new(all_prefixes)) == 16_000
  end

  test "generate v7 with invalid precision raises an ArgumentError" do
    assert_raise ArgumentError, ~r/unsupported precision/, fn ->
      Ecto.UUID.generate(version: 7, precision: :foo)
    end
  end

  test "generate v7 with invalid opts raises an ArgumentError" do
    assert_raise ArgumentError, ~r/unsupported options for v7/, fn ->
      Ecto.UUID.generate(version: 7, precision: :monotonic, foo: :bar)
    end
  end

  test "to_datetime from uuid v7" do
    {uuid, now} = uuidv7_now()
    assert now == Ecto.UUID.to_datetime(uuid)

    uuid = Ecto.UUID.generate(version: 7, precision: :monotonic)
    assert %DateTime{} = Ecto.UUID.to_datetime(uuid)
  end

  test "to_datetime raises ArgumentError on UUID v4" do
    assert_raise ArgumentError, "to_datetime doesn't support UUID v4", fn ->
      Ecto.UUID.to_datetime(Ecto.UUID.generate())
    end
  end

  test "to_unix" do
    {uuid, now} = uuidv7_now()
    assert DateTime.to_unix(now, :millisecond) == Ecto.UUID.to_unix(uuid, :millisecond)

    assert num = Ecto.UUID.to_unix(Ecto.UUID.generate(version: 7), :millisecond)
    assert {:ok, %DateTime{}} = DateTime.from_unix(num, :millisecond)

    uuid = Ecto.UUID.generate(version: 7, precision: :monotonic)
    assert num = Ecto.UUID.to_unix(uuid, :millisecond)

    assert {:ok, %DateTime{}} = DateTime.from_unix(num, :millisecond)
  end

  test "to_unix with precision argument" do
    {uuid, now} = uuidv7_now()
    assert DateTime.to_unix(now, :second) == Ecto.UUID.to_unix(uuid, :second)
  end

  test "to_unix raises ArgumentError on UUID v4" do
    assert_raise ArgumentError, "to_unix doesn't support UUID v4", fn ->
      Ecto.UUID.to_unix(Ecto.UUID.generate())
    end
  end

  test "extract version" do
    assert 4 = Ecto.UUID.version(Ecto.UUID.generate())
    assert 7 = Ecto.UUID.version(Ecto.UUID.generate(version: 7))

    # It generalizes to other versions
    assert 1 = Ecto.UUID.version("1df7a830-76ee-11f1-ab07-0242ac120002")
    assert 8 = Ecto.UUID.version("10b0e08c-acaf-81c1-be47-8e84b7ea32ce")
  end

  test "version raises ArgumentError on invalid UUID" do
    for invalid <- ["short", <<1, 2, 3>>, nil, 123] do
      assert_raise ArgumentError, ~r/cannot dump given UUID to binary/, fn ->
        Ecto.UUID.version(invalid)
      end
    end
  end

  defp uuidv7_now() do
    now = DateTime.utc_now() |> DateTime.truncate(:millisecond)
    timestamp = DateTime.to_unix(now, :millisecond)
    <<rand_a::12, _::6, rand_b::62>> = :crypto.strong_rand_bytes(10)
    uuid = <<timestamp::48, 7::4, rand_a::12, 2::2, rand_b::62>>
    {uuid, now}
  end
end
