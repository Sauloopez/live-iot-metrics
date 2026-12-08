#ifndef NODE_CLOCK_H
#define NODE_CLOCK_H

#include <sys/time.h>
#include <time.h>
#include "../../domain/repositories/IClock.h"
#include "Ds3231Clock.h"

// Clock used by the node: the DS3231 when it is mounted, the ESP32 internal clock otherwise.
//
// On boot the DS3231 time is copied to the system clock, so the rest of the firmware (and
// libraries) can use time() without touching I2C. The internal clock keeps running through
// deep sleep but not through a power loss, and drifts much more than the DS3231.
class NodeClock : public IClock {
public:
    explicit NodeClock(Ds3231Clock& rtc) : rtc(rtc) {}

    void begin() {
        rtc.begin();
        loadFromRtc();
    }

    bool hasExternalRtc() const { return rtc.isPresent(); }

    // True once the system clock holds the DS3231 time (copied from it or set on both)
    bool timeLoadedFromRtc() const { return loadedFromRtc; }

    Ds3231Clock::Diagnostics rtcDiagnostics() { return rtc.diagnose(); }

    // With a DS3231 the time is only valid once the system clock was loaded from it: a clock
    // that answers after boot must not make the unset system time look valid
    bool isValid() override {
        if (rtc.refreshPresence()) {
            if (!loadedFromRtc) loadFromRtc();
            return loadedFromRtc && rtc.isValid();
        }
        return systemNow() >= MIN_VALID_TIME;
    }

    uint32_t now() override {
        if (!loadedFromRtc && rtc.refreshPresence()) loadFromRtc();
        return systemNow();
    }

    bool set(uint32_t unixTime) override {
        setSystemTime(unixTime);
        if (!rtc.refreshPresence()) return true;
        bool stored = rtc.set(unixTime);
        if (stored) loadedFromRtc = true;
        return stored;
    }

private:
    // Anything before 2024-01-01 means the clock was never set
    static const uint32_t MIN_VALID_TIME = 1704067200;

    Ds3231Clock& rtc;
    bool loadedFromRtc = false;

    void loadFromRtc() {
        if (!rtc.isPresent() || !rtc.isValid()) return;
        uint32_t t = rtc.now();
        if (t == 0) return;
        setSystemTime(t);
        loadedFromRtc = true;
    }

    static uint32_t systemNow() {
        time_t t = time(nullptr);
        return t > 0 ? static_cast<uint32_t>(t) : 0;
    }

    static void setSystemTime(uint32_t unixTime) {
        struct timeval tv = {static_cast<time_t>(unixTime), 0};
        settimeofday(&tv, nullptr);
    }
};

#endif // NODE_CLOCK_H
