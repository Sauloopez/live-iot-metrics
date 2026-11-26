defmodule LiveMetrics.CoapServerTest do
  # Not async: the end-to-end test goes through the global MetricsBuffer, whose insert
  # task needs the shared sandbox connection
  use LiveMetrics.DataCase, async: false

  alias LiveMetrics.CoapServer
  alias LiveMetrics.Models.{Nodes, Sensor, SensorReading}

  @ch_id {{127, 0, 0, 1}, 5683}

  defp content(payload, format \\ "application/json"),
    do: {:coap_content, :undefined, 60, format, [], payload}

  test "discover returns the prefix as an endpoint" do
    assert CoapServer.coap_discover(["metrics"], nil) == [{:absolute, ["metrics"], []}]
  end

  test "GET /greetings answers hello" do
    assert {:coap_content, _, _, _, _, "Hello from CoAP!"} =
             CoapServer.coap_get(@ch_id, ["greetings"], nil, nil, nil)
  end

  test "GET on an unknown path is not found" do
    assert CoapServer.coap_get(@ch_id, ["unknown"], nil, nil, nil) == {:error, :not_found}
  end

  test "POST /metrics rejects invalid JSON and other content types" do
    assert CoapServer.coap_post(@ch_id, ["metrics"], nil, content("{invalid")) ==
             {:error, :bad_request}

    assert CoapServer.coap_post(@ch_id, ["metrics"], nil, content("{}", "text/plain")) ==
             {:error, :bad_request}
  end

  test "POST on an unknown path is not found" do
    assert CoapServer.coap_post(@ch_id, ["unknown"], nil, content("{}")) == {:error, :not_found}
  end

  test "PUT and DELETE are not allowed" do
    assert CoapServer.coap_put(@ch_id, ["metrics"], nil, nil) == {:error, :method_not_allowed}
    assert CoapServer.coap_delete(@ch_id, ["metrics"], nil) == {:error, :method_not_allowed}
  end

  describe "POST /metrics end to end" do
    setup do
      test_pid = self()
      handler_id = {__MODULE__, make_ref()}

      # Notifies the test when the buffer task has run the batch insert, so the test does
      # not have to sleep waiting for the flush
      :telemetry.attach(
        handler_id,
        [:live_metrics, :repo, :query],
        fn _event, _measurements, %{query: query}, _config ->
          if query =~ "insert_reading_in_batch", do: send(test_pid, :batch_inserted)
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)
    end

    test "stores the reading sent by a node (ESP32 payload format)" do
      mac = LiveMetrics.Fixtures.unique_mac()

      # ArduinoJson serializes 1.0 as the integer 1
      payload = Jason.encode!(%{"m" => mac, "s" => 1, "t" => "Light", "p" => 1, "v" => 1966.3})

      assert {:ok, :created, {:coap_content, _, _, _, _, "OK"}} =
               CoapServer.coap_post(@ch_id, ["metrics"], nil, content(payload))

      send(LiveMetrics.MetricsBuffer, :flush)
      assert_receive :batch_inserted, 2_000

      node = Repo.get_by!(Nodes, mac: mac)
      sensor = Repo.get_by!(Sensor, node_id: node.id, node_sensor_id: 1)
      assert sensor.sensor_type == "light"
      assert sensor.precision == 1.0

      assert [%{value: 1966.3}] =
               Repo.all(from r in SensorReading, where: r.sensor_id == ^sensor.id)
    end
  end

  describe "nodes with local storage" do
    alias LiveMetrics.Health.NodeStatusReport
    alias LiveMetrics.{SensorsBuffer, StatusBuffer, SyncBuffer}
    alias LiveMetrics.Sync.{DataFrame, Ingest}

    @mac_bytes <<0x02, 0x00, 0x00, 0x00, 0xC0, 0x01>>
    @mac "02:00:00:00:C0:01"

    # The sandbox rolls the database back after each test; the cached watermarks must go too
    setup do
      SyncBuffer.clear_cache()
      on_exit(&SyncBuffer.clear_cache/0)
    end

    defp record(seq, sensor_id, value),
      do:
        <<0x84, 0x1A, seq::32, 0x1A, 1_762_164_450 + seq * 60::32, sensor_id, 0xFA,
          value::float-32>>

    defp sync_payload(seqs, sensor_id \\ 1) do
      records = Enum.map_join(seqs, &record(&1, sensor_id, &1 * 1.0))
      @mac_bytes <> DataFrame.build(0, Enum.min(seqs), Enum.count(seqs), records)
    end

    # A frame with no records only asks for the watermark
    defp poll_payload, do: @mac_bytes <> DataFrame.build(0, 1, 0, <<>>)

    defp post_sync(payload) do
      {:ok, :created, {:coap_content, _, _, _, _, <<acked::little-32, time::little-32>>}} =
        CoapServer.coap_post(@ch_id, ["sync"], nil, content(payload, :undefined))

      {acked, time}
    end

    test "POST /sync answers at once and confirms the frame in a later exchange" do
      # Answered before anything is stored: still the previous watermark
      {acked, time} = post_sync(sync_payload(1..5))
      assert acked == 0
      assert abs(time - System.os_time(:second)) < 5

      SyncBuffer.drain()
      assert Ingest.acked_seq(@mac) == 5
      assert {5, _} = post_sync(poll_payload())
    end

    test "resends and out of order frames are stored once and in order" do
      post_sync(sync_payload(6..10))
      post_sync(sync_payload(1..5))
      post_sync(sync_payload(3..7))
      SyncBuffer.drain()

      assert Ingest.acked_seq(@mac) == 10
      node = Repo.get_by!(Nodes, mac: @mac)
      sensor = Repo.get_by!(Sensor, node_id: node.id, node_sensor_id: 1)

      assert Repo.aggregate(from(r in SensorReading, where: r.sensor_id == ^sensor.id), :count) ==
               10
    end

    test "POST /sync applies a SKIP in order with the measurements around it" do
      post_sync(sync_payload(31..35))
      post_sync(@mac_bytes <> DataFrame.build_skip(1, 11, 30))
      post_sync(sync_payload(1..10))
      SyncBuffer.drain()

      assert Ingest.acked_seq(@mac) == 35
      assert {35, _} = post_sync(poll_payload())
      assert [%{from_seq: 11, to_seq: 30, lost: 20}] = LiveMetrics.Sync.NodeSyncGap.recent(@mac)
    end

    test "POST /sync rejects a damaged frame without queueing it" do
      <<head::binary-size(20), byte, rest::binary>> = sync_payload(1..3)
      damaged = <<head::binary, Bitwise.bxor(byte, 0xFF), rest::binary>>

      assert CoapServer.coap_post(@ch_id, ["sync"], nil, content(damaged, :undefined)) ==
               {:error, :bad_request}

      SyncBuffer.drain()
      assert Ingest.acked_seq(@mac) == 0
    end

    test "POST /sensors types the measurements of the node" do
      sensors =
        Jason.encode!(%{
          "mc" => String.downcase(@mac),
          "d" => [%{"i" => 7, "t" => "Water_Temperature", "pr" => 1}]
        })

      assert {:ok, :created, _} = CoapServer.coap_post(@ch_id, ["sensors"], nil, content(sensors))
      SensorsBuffer.drain()

      post_sync(sync_payload(1..2, 7))
      SyncBuffer.drain()

      node = Repo.get_by!(Nodes, mac: @mac)

      assert Repo.get_by!(Sensor, node_id: node.id, node_sensor_id: 7).sensor_type ==
               "water_temperature"
    end

    test "POST /status stores a health report sent over CoAP" do
      status =
        Jason.encode!(%{
          "mc" => @mac,
          "v" => "coap",
          "b" => %{"mv" => 3900, "p" => 68},
          "st" => %{"pd" => 12}
        })

      assert {:ok, :created, _} = CoapServer.coap_post(@ch_id, ["status"], nil, content(status))
      StatusBuffer.drain()

      assert [%{transport: "coap", battery_percent: 68, pending: 12}] =
               NodeStatusReport.recent(@mac)
    end

    test "POST /status forwarded by a LoRa gateway node is stored as LoRa" do
      status =
        Jason.encode!(%{
          "mc" => @mac,
          "v" => "lora_field",
          "gw" => "b4:bf:e9:04:e6:c4",
          "b" => %{"mv" => 3800, "p" => 50}
        })

      assert {:ok, :created, _} = CoapServer.coap_post(@ch_id, ["status"], nil, content(status))
      StatusBuffer.drain()

      assert [%{transport: "lora", gateway_mac: "B4:BF:E9:04:E6:C4", variant: "lora_field"}] =
               NodeStatusReport.recent(@mac)
    end

    test "accepts the exact status a LoRa gateway node builds (NodeReportCodec::statusJson)" do
      # Copied from iot-node/test/test_native_gateway (test_status_codec_round_trip_and_json)
      status =
        ~s({"mc":"02:00:00:00:00:A1","v":"lora_field","gw":"B4:BF:E9:04:E6:C4",) <>
          ~s("c":{"t":1762164450,"v":true},"b":{"mv":3912,"p":69},) <>
          ~s("st":{"n":1201,"a":1000,"pd":200,"f":2097152,"tt":2228224,"fw":1,"dr":2},) <>
          ~s("pw":{"bc":96,"aw":153000,"rr":8,"lp":false}})

      assert {:ok, :created, _} = CoapServer.coap_post(@ch_id, ["status"], nil, content(status))
      StatusBuffer.drain()

      assert [report] = NodeStatusReport.recent("02:00:00:00:00:A1")
      assert {report.transport, report.gateway_mac} == {"lora", "B4:BF:E9:04:E6:C4"}
      assert {report.pending, report.dropped_values, report.awake_ms} == {200, 2, 153_000}
      refute report.low_power
    end

    test "invalid status or sensor lists are rejected" do
      assert CoapServer.coap_post(@ch_id, ["status"], nil, content("{}")) ==
               {:error, :bad_request}

      assert CoapServer.coap_post(@ch_id, ["sensors"], nil, content("nope")) ==
               {:error, :bad_request}
    end
  end
end
