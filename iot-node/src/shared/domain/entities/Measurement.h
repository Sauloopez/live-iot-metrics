#ifndef MEASUREMENT_H
#define MEASUREMENT_H

#include <stdint.h>

// One sensor value taken by the node. `seq` is assigned by the store and grows by one for
// every measurement the node ever records, so the server can confirm "everything up to N".
struct Measurement {
    uint32_t seq;
    uint32_t ts;        // Unix time in seconds, from the node clock
    uint16_t sensorId;
    float value;
};

// A record with this sensor id is not a measurement but a gap marker: measurements from `ts`
// to `seq` do not exist (they were lost before reaching this store). The sync sends it as a
// SKIP frame. Sensor ids configured on a node are always smaller.
static const uint16_t GAP_SENSOR_ID = 0xFFFF;

// Synchronization progress of the local store.
struct StoreStatus {
    uint32_t nextSeq;      // seq the next measurement will get
    uint32_t ackedSeq;     // highest seq confirmed by the server (0 = none)
    uint32_t lostSeq;      // measurements up to here are gone (storage full, D4) but the
                           // server was not told yet: a SKIP frame declares them

    // Not confirmed by the server yet, including a lost run still to be declared
    uint32_t pending() const { return nextSeq - 1 - ackedSeq; }

    // Lost and not yet declared to the server
    uint32_t lost() const { return lostSeq > ackedSeq ? lostSeq - ackedSeq : 0; }

    // First seq still kept in the store
    uint32_t firstKept() const { return (lostSeq > ackedSeq ? lostSeq : ackedSeq) + 1; }
};

#endif // MEASUREMENT_H
