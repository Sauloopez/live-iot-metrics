#ifndef POWER_POLICY_H
#define POWER_POLICY_H

#include <stdint.h>
#include "WakeCycle.h"

// What to do with the battery level. Pure logic, no hardware access.
//
// Below CRITICAL_MV the node shuts down in order (stops measuring, writes what is queued) and
// hibernates, so the brownout reset never hits in the middle of a flash write. It only resumes
// above RESUME_MV (hysteresis): a sagging cell recovers a little at rest, and without the gap
// the node would wake, draw current, fall below the threshold again and loop.
//
// Under NO_BATTERY_MV nothing is connected to the divider: the board runs from USB or a fixed
// supply and must not hibernate.
namespace PowerPolicy {

static const uint32_t NO_BATTERY_MV = 2000;
static const uint32_t CRITICAL_MV = 3400;  // ~2 % of a Li-ion cell
static const uint32_t RESUME_MV = 3600;    // ~15 %
static const uint32_t HIBERNATE_SECONDS = 60 * 60;

enum class Supply { External, Ok, Critical };

inline Supply classify(uint32_t millivolts, bool wasCritical) {
    if (millivolts < NO_BATTERY_MV) return Supply::External;
    uint32_t threshold = wasCritical ? RESUME_MV : CRITICAL_MV;
    return millivolts < threshold ? Supply::Critical : Supply::Ok;
}

// The service button means an operator is there (probably to change the battery or extract
// data): attend USB even with a critical battery.
inline bool shouldHibernate(Supply supply, WakeCycle::WakeReason reason) {
    return supply == Supply::Critical && reason != WakeCycle::WakeReason::ServiceButton;
}

} // namespace PowerPolicy

#endif // POWER_POLICY_H
