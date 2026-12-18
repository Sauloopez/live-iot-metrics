# LiveMetrics

_Versión en español: [README.es.md](README.es.md)._

IoT platform to monitor any physical variable in real time: a crop, an aquarium, a room, a warehouse, a lab process or a test bench. ESP32 nodes read sensors and send measurements over **CoAP** (UDP) to a **Phoenix LiveView** server, which stores them in **TimescaleDB** and shows them live.

Each **reading** is a tracking session with a start and an end in an area, and it is evaluated against a **reading definition**: the expected minimum/maximum ranges per sensor type.

```mermaid
flowchart LR
    subgraph Node["ESP32 node (iot-node/)"]
        S[Sensors] --> F[Firmware]
    end
    F -- "CoAP POST /metrics<br/>UDP 5683" --> C[CoapServer]
    subgraph Server["Phoenix server (laptop)"]
        C --> B[MetricsBuffer] --> P[Metrics.Processor]
        P -- insert_reading_in_batch --> DB[(TimescaleDB)]
        P -- PubSub --> UI[LiveView dashboard]
    end
    UI -. "Web Serial (USB)<br/>configuration" .-> F
```

## Contents

- [Concepts](#concepts)
- [Requirements](#requirements)
- [Running the server](#running-the-server)
- [Node firmware](#node-firmware)
  - [Node configurations](#node-configurations)
- [Configuring the node over USB](#configuring-the-node-over-usb)
- [Drivers and calibration](#drivers-and-calibration)
- [Example setups](#example-setups)
- [CoAP protocol](#coap-protocol)
- [Troubleshooting](#troubleshooting)
- [Development](#development)

## Concepts

| Concept                | Description                                                                                                                                                          |
| ---------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Node**               | An ESP32. It is identified by its MAC and registers itself with the first measurement that arrives.                                                                  |
| **Sensor**             | A node input (`id` + `type`). It is also registered automatically. It can be enabled or disabled from **Devices**; measurements from inactive sensors are discarded. |
| **Measurement**        | A value sent by a sensor at a point in time.                                                                                                                         |
| **Area**               | Physical space where readings take place (greenhouse, warehouse, aquarium, lab…).                                                                                    |
| **Reading definition** | Set of `min`–`max` ranges per `sensor_type` (for example `temperature` between 18 and 30). It is reused across readings.                                             |
| **Reading**            | Tracking of a definition in an area over a period, with associated nodes whose measurements are evaluated against the definition's ranges.                           |

> The `type` configured on the sensor must match the reading definition's `sensor_type` exactly (the server lowercases it).
>
> The code and the database keep the original names: reading definitions are `recipes` and readings are `recipe_batch`.

## Why references to recipes and batches?

An earlier scope of the project was real-time monitoring of biopreparations for organic agriculture; however, the final product grew beyond that expected scope.

## Requirements

**Server**

- Elixir 1.15+ with a compatible Erlang/OTP
- Docker and Docker Compose (for TimescaleDB)
- Chromium-based browser (Chrome, Edge, Brave) for Web Serial configuration

**Node**

- ESP32 DevKit board (`esp32dev`)
- [PlatformIO](https://platformio.org/) (CLI or VS Code extension)
- **Data** USB cable

## Running the server

1. Create the `.env` file at the project root:

   ```env
   DB_PASSWORD=secure-password
   DB_USER=root
   DB_NAME=metrics
   ```

2. Start the database (data is persisted in `./data`):

   ```bash
   docker compose --env-file .env up -d
   ```

3. Install dependencies, create the database and run migrations:

   ```bash
   mix setup
   ```

4. Start the server:

   ```bash
   mix phx.server
   # or with an interactive shell
   iex -S mix phx.server
   ```

   - Dashboard: [`http://localhost:4000`](http://localhost:4000)
   - CoAP server: `udp://0.0.0.0:5683`

5. Open the CoAP port in the firewall so nodes on the network can reach the laptop (Fedora example):

   ```bash
   sudo firewall-cmd --add-port=5683/udp --permanent
   sudo firewall-cmd --reload
   ```

### Screens

| Route               | Purpose                                              |
| ------------------- | ---------------------------------------------------- |
| `/`                 | Dashboard: areas and ongoing readings                |
| `/devices`          | Registered nodes and their sensors (enable/disable)  |
| `/devices/setup`    | Configure a node over USB (WiFi, CoAP and sensors)   |
| `/recipes`          | Reading definitions and their ranges per sensor type |
| `/recipe-batch/:id` | Reading detail: live charts per sensor               |

## Node firmware

The firmware lives in [`iot-node/`](iot-node/) and is organized in layers: `domain` (entities), `usecases`, `infrastructure` (LittleFS/NVS, CoAP, NTP, sensors) and `presentation` (serial API).

```bash
cd iot-node
pio run -t upload        # build and flash
pio device monitor       # serial monitor at 115200 baud
```

The configuration (WiFi, CoAP server and sensors) is stored in the node's flash, so it survives restarts and changing it does not require recompiling.

### Node configurations

Each transport is built as a separate firmware configuration (a PlatformIO environment). They share the code in `iot-node/src/shared/` (sensors, storage engine, sync protocol, serial API) and add their own folder. Switching configuration requires reflashing; `info` reports the configuration (`v`), and the web app only offers what it supports.

| Configuration  | Build                                 | Transport                | Status                                |
| -------------- | ------------------------------------- | ------------------------ | ------------------------------------- |
| `coap`         | `pio run -e coap -t upload` (default) | WiFi → CoAP + USB        | ✅                                    |
| `isolated`     | `pio run -e isolated -t upload`       | USB only (no WiFi)       | ✅                                    |
| `lora_field`   | —                                     | LoRa P2P → gateway + USB | 🚧 logic ready, no radio hardware yet |
| `lora_gateway` | —                                     | LoRa P2P + CoAP + USB    | 🚧 logic ready, no radio hardware yet |

Both `coap` and `isolated` use the `partitions/tundra.csv` partition table, with a `data` partition (~2 MB) for the measurements. **Flashing that table over an old node erases its configuration** (WiFi, CoAP and sensors): send it again from `/devices/setup`.

**`coap`**: the networked node. It stores every measurement and uploads it in acknowledged batches (`POST /sync`, see [Nodes with storage](#nodes-with-storage)), so it does not lose data while WiFi is down; anything left can also be extracted over USB. It takes the time from NTP and from each server acknowledgement.

**`isolated`**: for sites with no network at all. The node measures on a fixed schedule, stores everything in its internal flash and sleeps in between; an operator extracts the data over USB from **Devices → Extract data via USB** (`/devices/sync`).

- **Deep sleep cycle:** each wake-up reads **all** sensors, so the cycle follows the shortest `interval` configured (minimum 10 s). Use long intervals (e.g. `900000`, 15 min) on battery: one sensor at 10 s wakes the node every 10 s.
- **Service mode:** on power-on or when the **BOOT** button (GPIO0) is pressed, the node stays awake attending USB until 5 minutes pass without commands. A sleeping node does not answer the serial port: press BOOT before connecting.
- **Clock:** a DS3231 RTC (I²C, SDA 21 / SCL 22, with a CR2032 coin cell) dates each measurement. The browser sets it on every connection. Measurements taken without a valid time are stored with `ts = 0` and discarded on import. Diagnose it with the `rtc` and `i2c` commands.
- **Battery:** 100 kΩ / 100 kΩ divider (plus 100 nF) from the battery to **GPIO39 (VN)**. Below 3400 mV the node hibernates for 1 h and resumes above 3600 mV; below 2000 mV it assumes there is no battery (USB or fixed supply) and never hibernates. The BOOT button skips hibernation so the data can still be extracted.
- **Sensor power:** GPIO25 switches the sensors (MOSFET), only powered while measuring.
- **Analog pins:** with no WiFi, ADC2 pins (4, 13, 14, 25–27…) also work. Prefer ADC1 anyway if the node may later run `coap`.

| Function         | Pins           |
| ---------------- | -------------- |
| DS3231 RTC (I²C) | SDA 21, SCL 22 |
| Service button   | 0 (BOOT)       |
| Sensor power     | 25             |
| Battery          | 39 (VN)        |

## Configuring the node over USB

From **Devices → Configure via USB** (`/devices/setup`):

1. **Connect to device** and choose the ESP32's port. The screen identifies the node by its MAC.
2. **WiFi**: network SSID and password. They are sent straight from the browser; the password never goes through the server.
3. **CoAP server**: the laptop's **local** IP (`ip a`; `localhost` does not work) and port `5683`.
4. **Sensors**: choose a preset or fill in the fields and press **Add and send to node**. The sensor is saved to the database (which assigns its ID) and sent to the node.
5. If the node was already connected to another network, restart it (`EN` button) so it uses the new WiFi. CoAP and sensor changes apply without restarting.

Each sensor shows whether the node matches the database: **Synced**, **Differs** or **Not on node**. **Send all to node** resends the ones that differ and **Delete all** removes every sensor of the node on both sides. The terminal shows the commands sent (`->`) and the node's responses (`<-`).

> Requires firmware with the `info` command. If "Could not identify the node: Unknown command" appears, reflash the node.

### Serial API

One CLI-style command per line, at 115200 baud; they can be typed by hand in a serial monitor (`pio device monitor -b 115200`). Responses are JSON with one or two character keys. The full reference for the syntax, commands and responses is in [`docs/tundra/SERIAL_API.en.md`](docs/tundra/SERIAL_API.en.md).

```text
ping
wifi set ssid=MyNetwork password=secret
wifi get
coap set host=192.168.1.50 port=5683
coap get
sensor add id=1 pin=34 type=temperature driver=analog precision=0.0806 offset=0 interval=10000
sensor update id=1 pin=34 type=temperature driver=analog precision=0.0806 offset=-1.5 interval=10000
sensor remove id=1
sensor list
```

Values with spaces go in double quotes: `wifi set ssid="My network" password="secret"`.

| Field       | Description                                      | Default   |
| ----------- | ------------------------------------------------ | --------- |
| `id`        | Sensor identifier within the node                | required  |
| `pin`       | GPIO                                             | required  |
| `type`      | Variable name; must match the reading definition | `unknown` |
| `driver`    | `analog`, `dht22_temp`, `dht22_hum`, `ds18b20`   | `analog`  |
| `precision` | Multiplying factor                               | `1.0`     |
| `offset`    | Value added after multiplying                    | `0.0`     |
| `interval`  | Milliseconds between measurements                | `10000`   |

## Drivers and calibration

Each measurement is computed as:

```
value = driver_value × precision + offset
```

| Driver       | Driver value                                              | Notes                                                                            |
| ------------ | --------------------------------------------------------- | -------------------------------------------------------------------------------- |
| `analog`     | 12-bit ADC, `0`–`4095` (≈ 0–3.3 V), average of 10 samples | Use **ADC1 pins only**: 32, 33, 34, 35, 36, 39. ADC2 does not work with WiFi on. |
| `dht22_temp` | Temperature in °C                                         | DHT22 / AM2302. Two sensors can share the same pin (temperature + humidity).     |
| `dht22_hum`  | Relative humidity in %                                    | Minimum sampling period of 2 s.                                                  |
| `ds18b20`    | Temperature in °C                                         | 1-Wire bus, first sensor on the bus. Each measurement takes ~750 ms.             |

If a digital sensor does not respond (disconnected or miswired), the node does not send the measurement and logs a warning on the serial monitor.

**Two-point calibration (analog sensors).** Measure the raw value under two known conditions, `(raw₁, v₁)` and `(raw₂, v₂)`; to see it, temporarily set `precision = 1` and `offset = 0`. Then:

```
precision = (v₂ − v₁) / (raw₂ − raw₁)
offset    = v₁ − raw₁ × precision
```

> ⚠️ No ESP32 GPIO tolerates more than **3.3 V**. Sensors with a 5 V output need a voltage divider.

## Example setups

The presets on the configuration screen match these setups. They are examples: the system works for any variable a sensor can measure. All components are common in electronics stores.

### 1. Potted plant (analog)

Monitors a plant's temperature, light and soil moisture.

**Materials:** ESP32, breadboard, jumpers, LM35DZ, GL5528 LDR photoresistor, 10 kΩ resistor, v1.2 capacitive soil moisture sensor.

```
LM35 (flat side facing you):  [+Vs]   [Vout]   [GND]
                                │        │        │
                             VIN (5V)  GPIO34    GND

LDR (voltage divider):
  3V3 ── LDR ──┬── GPIO35
               └── 10kΩ ── GND

Soil moisture v1.2:  VCC → 3V3 | GND → GND | AOUT → GPIO32
```

| ID  | Pin | Type            | Driver | Precision | Offset | Interval |
| --- | --- | --------------- | ------ | --------- | ------ | -------- |
| 1   | 34  | `temperature`   | analog | 0.0806    | 0      | 10000    |
| 2   | 35  | `light`         | analog | 0.02442   | 0      | 10000    |
| 3   | 32  | `soil_moisture` | analog | -0.058824 | 176.47 | 30000    |

- The LM35 is powered with 5 V, but its output (10 mV/°C) stays below 1.5 V, so it is safe for the GPIO. Adjust the `offset` by comparing with a thermometer.
- `light` goes from 0 (dark) to 100 (full light); it is a relative measure, not lux.
- `soil_moisture` assumes a raw 3000 when dry (0 %) and 1300 submerged in water (100 %). Recalibrate with your sensor (see [calibration](#drivers-and-calibration)).

**Suggested definition — "Basil":** `temperature` 18–30 · `light` 30–90 · `soil_moisture` 40–80.

### 2. Room or greenhouse climate (DHT22 + light)

Tracks the air climate of an enclosed space.

**Materials:** ESP32, DHT22 module (3 pins, with built-in pull-up), GL5528 LDR and 10 kΩ resistor.

```
DHT22 (module):  + → 3V3 | out → GPIO27 | - → GND
  (bare 4-pin sensor: add 10kΩ between DATA and 3V3)

LDR:  3V3 ── LDR ──┬── GPIO35
                   └── 10kΩ ── GND
```

| ID  | Pin | Type              | Driver     | Precision | Offset | Interval |
| --- | --- | ----------------- | ---------- | --------- | ------ | -------- |
| 1   | 27  | `air_temperature` | dht22_temp | 1.0       | 0      | 10000    |
| 2   | 27  | `air_humidity`    | dht22_hum  | 1.0       | 0      | 10000    |
| 3   | 35  | `light`           | analog     | 0.02442   | 0      | 10000    |

**Suggested definitions:**

- "Office comfort": `air_temperature` 20–26 · `air_humidity` 40–60.
- "Germination": `air_temperature` 22–28 · `air_humidity` 70–90 · `light` 20–70.

### 3. Aquarium or water container (DS18B20)

Measures water temperature with a submersible probe.

**Materials:** ESP32, submersible DS18B20 (cable with a steel tip), 4.7 kΩ resistor.

```
DS18B20:  Red → 3V3 | Yellow (DQ) → GPIO26 | Black → GND
          4.7kΩ between DQ and 3V3 (required)
```

| ID  | Pin | Type                | Driver  | Precision | Offset | Interval |
| --- | --- | ------------------- | ------- | --------- | ------ | -------- |
| 1   | 26  | `water_temperature` | ds18b20 | 1.0       | 0      | 10000    |

It can be combined with the DHT22 from setup 2 on the same node to measure water and air at the same time.

**Suggested definition — "Tropical aquarium":** `water_temperature` 24–28.

### 4. Test bench (potentiometer)

Simulates a variable without depending on the environment; useful for demos and for testing out-of-range alerts.

**Materials:** ESP32, 10 kΩ potentiometer.

```
Potentiometer:  end A → 3V3 | wiper → GPIO33 | end B → GND
```

| ID  | Pin | Type        | Driver | Precision | Offset | Interval |
| --- | --- | ----------- | ------ | --------- | ------ | -------- |
| 1   | 33  | `simulated` | analog | 0.02442   | 0      | 5000     |

With `precision = 0.02442` the knob covers 0–100. **Suggested definition — "Test":** `simulated` 30–70; turn the knob to the ends to go out of range.

### Recommended pins

| Use                      | Pins                                              |
| ------------------------ | ------------------------------------------------- |
| Analog (ADC1)            | 32, 33, 34, 35, 36 (VP), 39 (VN)                  |
| Digital (DHT22, DS18B20) | 4, 13, 14, 16, 17, 18, 19, 21, 22, 23, 25, 26, 27 |
| Avoid                    | 0, 2, 5, 12, 15 (boot), 6–11 (internal flash)     |

## CoAP protocol

Nodes send `POST coap://<server>:5683/metrics` (confirmable message, `application/json`):

```json
{ "m": "24:6F:28:AA:BB:CC", "s": 1, "t": "temperature", "p": 0.0806, "v": 25.1 }
```

| Key | Meaning                   |
| --- | ------------------------- |
| `m` | Node MAC                  |
| `s` | Sensor ID within the node |
| `t` | Sensor type               |
| `p` | Configured precision      |
| `v` | Already calibrated value  |

The server groups measurements in `MetricsBuffer` (batches of 10 or every second) and inserts them into TimescaleDB; new nodes and sensors are created in the same insert.

### Nodes with storage

A CoAP node with the data partition (`partitions/tundra.csv`) stores every measurement and uploads it in acknowledged batches, so it does not lose data when WiFi drops:

| Resource        | Body                                                                                                                                                       | Response                                            |
| --------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------- |
| `POST /sync`    | MAC (6 bytes) · DATA frame ([format](docs/tundra/SERIAL_API.en.md#data-frame)) or SKIP frame ([lost range](docs/tundra/SERIAL_API.en.md#skip-frame))       | `acked_seq u32 · server_time u32` (_little endian_) |
| `POST /sensors` | JSON `{"mc": MAC, "d": [{"i": id, "t": type, "pr": precision}]}`                                                                                           | `OK`                                                |
| `POST /status`  | JSON `{"mc": MAC, "v": variant, …}` with the keys of the `status` command; a LoRa gateway node adds `"gw"` (its MAC) when forwarding a field node's status | `OK`                                                |

All requests are **validated and queued**; the database is updated in the background and in batches (`SyncBuffer`, `SensorsBuffer`, `StatusBuffer`), so the node does not wait. That is why `acked_seq` is the **last mark already processed**: the acknowledgement of a frame arrives in a later exchange. The node sends in sequence with a window of 64 unacknowledged measurements, queries the mark with an empty frame when it has nothing new, and only releases what was acknowledged; if the mark does not advance in 3 consecutive queries, it resends from it (the server ignores repeats).

## Troubleshooting

| Symptom                                   | Likely cause                                                                                                                                 |
| ----------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| The node does not appear in **Devices**   | Firewall blocking UDP 5683, wrong CoAP IP, or node and laptop on different networks. Check `pio device monitor`.                             |
| Analog measurements at 0 or stuck at 4095 | ADC2 pin in use with WiFi, loose wire, or voltage outside 0–3.3 V.                                                                           |
| `returned no valid reading`               | DHT22/DS18B20 miswired or missing its pull-up resistor.                                                                                      |
| **Connect to Device** lists no ports      | Browser without Web Serial (use Chromium), charge-only USB cable, or no permission on `/dev/ttyUSB*` (add your user to the `dialout` group). |
| Measurements not evaluated in the reading | The sensor's `type` does not match the reading definition's `sensor_type`, or the sensor is inactive.                                        |

## Development

```bash
mix test                     # server tests (requires the database running)
mix precommit                # strict compile, formatting and tests

cd iot-node
pio test -e native           # firmware tests that run on the PC (storage)
pio test -e coap             # firmware tests on the board (requires the ESP32 connected)
```

## License

See [LICENSE](LICENSE).
