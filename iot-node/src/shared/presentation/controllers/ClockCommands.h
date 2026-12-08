#ifndef CLOCK_COMMANDS_H
#define CLOCK_COMMANDS_H

#include <Arduino.h>
#include <ArduinoJson.h>
#include <Wire.h>
#include <driver/gpio.h>
#include "SerialProtocol.h"
#include "../../domain/repositories/IClock.h"
#include "../../infrastructure/time/NodeClock.h"
#include "SerialController.h"

// `time` serial command for nodes that stamp measurements with their own clock. The setup
// screen sends the browser time on every connection, so the clock is corrected on each visit.
namespace ClockCommands {

inline void handleTimeCommand(IClock* clock, JsonObject& doc) {
    String action = doc["action"] | "";

    if (action == "get") {
        Serial.printf("{\"s\":\"ok\",\"t\":%lu,\"v\":%s}\n", static_cast<unsigned long>(clock->now()),
                      clock->isValid() ? "true" : "false");
    } else if (action == "set") {
        uint32_t ts = doc["ts"] | 0UL;
        if (ts < 1704067200UL) {  // before 2024: certainly not the current time
            SerialProtocol::error("Invalid timestamp");
        } else if (clock->set(ts)) {
            SerialProtocol::ok("Time set");
        } else {
            SerialProtocol::error("Failed to set time");
        }
    } else {
        SerialProtocol::error("Unknown action");
    }
}

inline void registerOn(SerialController& controller, IClock* clock) {
    controller.registerCommand("time", [clock](JsonObject& data) { handleTimeCommand(clock, data); });
}

// `rtc` serial command: raw DS3231 state, to tell a bad contact from a stopped oscillator.
//   {"s":"ok","pb":true,"ld":false,"r":true,"sr":true,"osf":true,"tr":true,"rt":1762164450,"t":12}
//   pb present at boot, ld boot time loaded from it, r responds now, sr/osf status register read
//   and oscillator-stop flag, tr/rt time registers read and their value, t system clock
inline void handleRtcCommand(NodeClock* clock) {
    Ds3231Clock::Diagnostics d = clock->rtcDiagnostics();
    Serial.printf("{\"s\":\"ok\",\"pb\":%s,\"ld\":%s,\"r\":%s,\"sr\":%s,\"osf\":%s,\"tr\":%s,\"rt\":%lu,\"t\":%lu}\n",
                  d.presentAtBoot ? "true" : "false", clock->timeLoadedFromRtc() ? "true" : "false",
                  d.responds ? "true" : "false", d.statusRead ? "true" : "false",
                  d.oscillatorStopped ? "true" : "false", d.timeRead ? "true" : "false",
                  static_cast<unsigned long>(d.time), static_cast<unsigned long>(clock->now()));
}

// Every address that answers on the I2C bus, e.g. {"s":"ok","bus":[87,104]} for a ZS-042
// module (AT24C32 EEPROM at 0x57, DS3231 at 0x68). An empty list means no power or no pull-ups.
// The levels are read on GPIO21/22, the I2C pins of the isolated node.
inline void handleI2cScan() {
    String found;
    for (uint8_t address = 1; address < 127; address++) {
        Wire.beginTransmission(address);
        if (Wire.endTransmission() == 0) {
            if (found.length()) found += ",";
            found += address;
        }
    }
    // Idle lines must read 1 (pulled up); 0 means the module has no power or a line is shorted
    Serial.printf("{\"s\":\"ok\",\"bus\":[%s],\"sda\":%d,\"scl\":%d}\n", found.c_str(),
                  gpio_get_level(GPIO_NUM_21), gpio_get_level(GPIO_NUM_22));
}

inline void registerRtcDiagnostics(SerialController& controller, NodeClock* clock) {
    controller.registerCommand("rtc", [clock](JsonObject&) { handleRtcCommand(clock); });
    controller.registerCommand("i2c", [](JsonObject&) { handleI2cScan(); });
}

} // namespace ClockCommands

#endif // CLOCK_COMMANDS_H
