#ifndef SENSOR_USE_CASES_H
#define SENSOR_USE_CASES_H

#include "../domain/repositories/IRepositories.h"
#include <vector>

// The sensor list is cached: the main loop asks for it on every pass, and reading the file
// each time wore the flash and, with no file yet, flooded the serial port with VFS errors.
// Every change goes through this class, which drops the cache.
class SensorUseCases {
private:
    ISensorConfigRepository* repository;
    std::vector<SensorConfig> cache;
    bool cached = false;

    bool changed(bool ok) {
        cached = false;
        return ok;
    }

public:
    SensorUseCases(ISensorConfigRepository* repo) : repository(repo) {}

    std::vector<SensorConfig> getSensors() {
        if (!cached) {
            cache = repository->loadAll();
            cached = true;
        }
        return cache;
    }

    bool addSensor(int id, int pin, const String& type, float precision, unsigned long interval_ms, float offset = 0.0f, const String& driver = SENSOR_DRIVER_ANALOG) {
        SensorConfig sensor(id, pin, type, precision, interval_ms, offset, driver);
        if (!sensor.isValid()) return false;
        return changed(repository->add(sensor));
    }

    bool updateSensor(int id, int pin, const String& type, float precision, unsigned long interval_ms, float offset = 0.0f, const String& driver = SENSOR_DRIVER_ANALOG) {
        SensorConfig sensor(id, pin, type, precision, interval_ms, offset, driver);
        if (!sensor.isValid()) return false;
        return changed(repository->update(sensor));
    }

    bool removeSensor(int id) {
        return changed(repository->remove(id));
    }
};

#endif // SENSOR_USE_CASES_H
