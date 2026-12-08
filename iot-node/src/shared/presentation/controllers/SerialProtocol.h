#ifndef SERIAL_PROTOCOL_H
#define SERIAL_PROTOCOL_H

#include <Arduino.h>

// Responses of the serial API. Keys have one or two characters to keep every line short
// (they travel over a 115200 baud link, and later over LoRa). Full reference with examples:
// docs/tundra/SERIAL_API.md
//
// Every response is one JSON object per line:
//
//   s   status        "ok" | "error"
//   m   message       human readable text (confirmations and errors)
//
// Command specific keys:
//
//   info            mc  MAC address            v   firmware variant ("coap", "isolated", ...)
//   sensor list     d   array of sensors, each:
//                       i   id      p   pin       t   type        dr  driver
//                       pr  precision           o   offset      iv  interval (ms)
//   wifi get        ss  SSID
//   coap get        h   host      pt  port
//   time get        t   Unix time (s)           v   clock valid (bool)
//   rtc             pb  DS3231 found at boot    ld  boot time loaded from it
//   (isolated)      r   answers now             sr  status register read
//                   osf oscillator-stop flag    tr  time registers read
//                   rt  DS3231 Unix time        t   system Unix time
//   i2c             bus addresses that answer (decimal)
//   (isolated)      sda, scl  idle level of the I2C lines (1 = pulled up)
//   status          c   clock    {t: Unix time, v: valid}
//   (isolated)      b   battery  {mv: millivolts, p: percent}
//                   st  storage  {n: next seq, a: acked seq, pd: pending, f: free bytes,
//                                 tt: total bytes, fw: failed writes, dr: dropped values}
//                   pw  power    {bc: boot count, aw: total awake ms, rr: reset reason,
//                                 lp: critical battery}
//   sync status     n   next seq    a  acked seq    pd  pending
//   sync credit     a   acked seq after applying the confirmation
//   sync end        l   last seq sent (message "Stream end")
//   (sync DATA frames are binary, see SyncStream.h)
namespace SerialProtocol {

inline void ok(const char* message) {
    Serial.printf("{\"s\":\"ok\",\"m\":\"%s\"}\n", message);
}

inline void error(const char* message) {
    Serial.printf("{\"s\":\"error\",\"m\":\"%s\"}\n", message);
}

} // namespace SerialProtocol

#endif // SERIAL_PROTOCOL_H
