#ifndef SERIAL_CONTROLLER_H
#define SERIAL_CONTROLLER_H

#include <Arduino.h>
#include <ArduinoJson.h>
#include <esp_log.h>
#include <functional>
#include <vector>
#include "CliParser.h"
#include "SerialProtocol.h"
#include "../../usecases/SensorUseCases.h"

// Command API over USB serial: one CLI line per command, one JSON line per reply
// (`time set ts=1762164450` -> `{"s":"ok","m":"Time set"}`). See CliParser.h for the syntax.
//
// Each line is turned into the action and parameters object the handlers read, so a handler
// sees `{"action":"set","ts":1762164450}` whatever the line looked like.
//
// Built in: `ping`, `info` and `sensor`. Each node configuration registers the commands it
// supports (e.g. `wifi`/`coap` for networked nodes, `time` for nodes with a clock), so a node
// never offers commands that make no sense for it.
//
// The first valid command silences the core and ESP-IDF logs until the next reboot: they are
// printed from other tasks (WiFi events, for example) and could land in the middle of a JSON
// reply or a binary sync frame. Logs stay visible on a plain serial monitor that sends nothing.
class SerialController {
public:
    using Handler = std::function<void(JsonObject&)>;

    SerialController(SensorUseCases* sensor, const String& mac = "", const String& variant = "")
        : sensorUseCases(sensor), deviceMac(mac), variant(variant) {}

    void registerCommand(const String& name, Handler handler) {
        commands.push_back({name, handler});
    }

    void begin() {
        SerialProtocol::ok("Serial controller ready");
    }

    // millis() of the last command received; used to leave service mode when idle
    uint32_t lastActivityMs() const { return lastActivity; }

    void handle() {
        if (Serial.available()) {
            String input = Serial.readStringUntil('\n');
            input.trim();

            if (input.length() == 0) return;
            lastActivity = millis();

            CliParser::Command line = CliParser::parse(input.c_str());
            if (!line.ok()) {
                SerialProtocol::error(line.error.c_str());
                return;
            }

            silenceLogs();

            DynamicJsonDocument doc(512);
            JsonObject data = doc.to<JsonObject>();
            fillData(line, data);
            String command = line.name.c_str();

            if (command == "sensor") {
                handleSensorCommand(data);
            } else if (command == "ping") {
                SerialProtocol::ok("pong");
            } else if (command == "info") {
                // Identifies the node to the web setup screen (same MAC sent in CoAP payloads)
                Serial.printf("{\"s\":\"ok\",\"mc\":\"%s\",\"v\":\"%s\"}\n", deviceMac.c_str(),
                              variant.c_str());
            } else if (!dispatchRegistered(command, data)) {
                SerialProtocol::error("Unknown command");
            }
        }
    }

private:
    void silenceLogs() {
        if (logsSilenced) return;
        logsSilenced = true;
        Serial.setDebugOutput(false);         // Arduino core logs (log_e, log_v, ...)
        esp_log_level_set("*", ESP_LOG_NONE);  // ESP-IDF logs
    }

    struct Command {
        String name;
        Handler handler;
    };

    SensorUseCases* sensorUseCases;
    bool logsSilenced = false;
    String deviceMac;
    String variant;
    std::vector<Command> commands;
    uint32_t lastActivity = 0;

    // Parameters that are text even when they look like a number (a WiFi network called "1234")
    static bool isTextParameter(const std::string& key) {
        return key == "ssid" || key == "password" || key == "host" || key == "type" || key == "driver";
    }

    static void fillData(const CliParser::Command& line, JsonObject& data) {
        // std::string is copied into the document (a const char* would only be referenced)
        if (!line.action.empty()) data["action"] = line.action;

        for (const auto& param : line.params) {
            const std::string& key = param.first;
            const CliParser::Value& value = param.second;
            if (isTextParameter(key)) {
                data[key] = value.text;
                continue;
            }
            switch (value.kind) {
                case CliParser::Value::Kind::Integer: data[key] = value.integer; break;
                case CliParser::Value::Kind::Real: data[key] = value.real; break;
                case CliParser::Value::Kind::Boolean: data[key] = value.boolean; break;
                default: data[key] = value.text; break;
            }
        }
    }

    bool dispatchRegistered(const String& name, JsonObject& data) {
        for (Command& command : commands) {
            if (command.name == name) {
                command.handler(data);
                return true;
            }
        }
        return false;
    }

    void handleSensorCommand(JsonObject& doc) {
        String action = doc["action"] | "";
        
        if (action == "add") {
            int id = doc["id"] | -1;
            int pin = doc["pin"] | -1;
            String type = doc["type"] | "unknown";
            float precision = doc["precision"] | 1.0f;
            float offset = doc["offset"] | 0.0f;
            String driver = doc["driver"] | SENSOR_DRIVER_ANALOG;
            unsigned long interval = doc["interval"] | 10000;
            
            if (id == -1 || pin == -1) {
                SerialProtocol::error("Missing id or pin");
                return;
            }

            if (!SensorConfig::isKnownDriver(driver)) {
                SerialProtocol::error("Unknown driver");
                return;
            }

            if (sensorUseCases->addSensor(id, pin, type, precision, interval, offset, driver)) {
                SerialProtocol::ok("Sensor added");
            } else {
                SerialProtocol::error("Failed to add sensor");
            }
        } else if (action == "update") {
            int id = doc["id"] | -1;
            int pin = doc["pin"] | -1;
            String type = doc["type"] | "unknown";
            float precision = doc["precision"] | 1.0f;
            float offset = doc["offset"] | 0.0f;
            String driver = doc["driver"] | SENSOR_DRIVER_ANALOG;
            unsigned long interval = doc["interval"] | 10000;
            
            if (id == -1 || pin == -1) {
                SerialProtocol::error("Missing id or pin");
                return;
            }

            if (!SensorConfig::isKnownDriver(driver)) {
                SerialProtocol::error("Unknown driver");
                return;
            }

            if (sensorUseCases->updateSensor(id, pin, type, precision, interval, offset, driver)) {
                SerialProtocol::ok("Sensor updated");
            } else {
                SerialProtocol::error("Failed to update sensor");
            }
        } else if (action == "remove") {
            int id = doc["id"] | -1;
            
            if (sensorUseCases->removeSensor(id)) {
                SerialProtocol::ok("Sensor removed");
            } else {
                SerialProtocol::error("Failed to remove sensor");
            }
        } else if (action == "list") {
            auto sensors = sensorUseCases->getSensors();
            
            DynamicJsonDocument response(2048);
            response["s"] = "ok";
            JsonArray data = response.createNestedArray("d");
            
            for (const auto& sensor : sensors) {
                JsonObject s = data.createNestedObject();
                s["i"] = sensor.id;
                s["p"] = sensor.pin;
                s["t"] = sensor.type;
                s["pr"] = sensor.precision;
                s["o"] = sensor.offset;
                s["dr"] = sensor.driver;
                s["iv"] = sensor.interval_ms;
            }
            
            serializeJson(response, Serial);
            Serial.println();
        } else {
            SerialProtocol::error("Unknown action");
        }
    }
};

#endif // SERIAL_CONTROLLER_H
