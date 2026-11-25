#ifndef STORAGE_TASK_H
#define STORAGE_TASK_H

#include <Arduino.h>
#include <atomic>
#include <freertos/FreeRTOS.h>
#include <freertos/queue.h>
#include <freertos/semphr.h>
#include <freertos/task.h>
#include "../../domain/repositories/IMeasurementStore.h"

// FreeRTOS task that owns the measurement store.
//
// Sensor readers only enqueue values (never block on the file system); this task writes them.
// Other tasks (USB sync, radio) use the store through withStore(), which holds the store mutex
// so a stream or an ack never runs in the middle of a write.
//
// `pending` counts values accepted but not yet written: it goes up before a value enters the
// queue and down only after it is on flash, so waitUntilIdle() never returns with a value
// still in flight (checking "queue empty" is not enough: the last value may be mid-write).
//
// shutdown() is the orderly stop (like handling SIGTERM): it refuses new values, writes what
// is queued and then keeps the store locked so nothing writes while power goes away. Values
// that could not be stored (queue full, after shutdown, or still queued when the shutdown
// timed out) are counted in droppedValues(), which survives deep sleep.
class StorageTask {
public:
    struct Pending {
        uint32_t ts;
        uint16_t sensorId;
        float value;
    };

    explicit StorageTask(IMeasurementStore& store) : store(store) {}

    bool begin(UBaseType_t queueLength = 32, UBaseType_t priority = 2, BaseType_t core = 1) {
        queue = xQueueCreate(queueLength, sizeof(Pending));
        mutex = xSemaphoreCreateMutex();
        if (!queue || !mutex) return false;
        return xTaskCreatePinnedToCore(&StorageTask::run, "storage", 4096, this, priority, &handle, core) ==
               pdPASS;
    }

    // Called by sensor readers. Returns false if the queue stayed full for `wait` ticks.
    bool enqueue(uint32_t ts, uint16_t sensorId, float value, TickType_t wait = 0) {
        if (!accepting || !queue) {
            dropped()++;
            return false;
        }
        Pending item{ts, sensorId, value};
        pending++;
        if (xQueueSend(queue, &item, wait) == pdTRUE) return true;
        pending--;
        dropped()++;
        return false;
    }

    // Runs `fn(store)` with exclusive access to the store.
    template <typename Fn>
    bool withStore(Fn fn, TickType_t wait = portMAX_DELAY) {
        if (xSemaphoreTake(mutex, wait) != pdTRUE) return false;
        fn(store);
        xSemaphoreGive(mutex);
        return true;
    }

    // Blocks until every queued value is written; used before going to deep sleep.
    bool waitUntilIdle(TickType_t timeout) {
        TickType_t start = xTaskGetTickCount();
        while (pending.load() != 0) {
            if (xTaskGetTickCount() - start >= timeout) return false;
            vTaskDelay(1);
        }
        return true;
    }

    // Orderly stop before deep sleep or restart. Returns false if something queued was lost.
    // Safe to call more than once and before begin().
    bool shutdown(TickType_t timeout) {
        if (!accepting) return lastShutdownClean;
        accepting = false;
        if (!queue) return lastShutdownClean = true;

        bool drained = waitUntilIdle(timeout);
        if (!drained) dropped() += pending.load();
        // Keep the store locked: a sync or ack must not start writing while powering down
        xSemaphoreTake(mutex, timeout);
        return lastShutdownClean = drained;
    }

    bool isAccepting() const { return accepting; }
    uint32_t failedWrites() const { return failed; }
    static uint32_t droppedValues() { return dropped(); }

private:
    IMeasurementStore& store;
    QueueHandle_t queue = nullptr;
    SemaphoreHandle_t mutex = nullptr;
    TaskHandle_t handle = nullptr;
    volatile uint32_t failed = 0;
    std::atomic<uint32_t> pending{0};
    volatile bool accepting = true;
    bool lastShutdownClean = true;

    // Lost since power on (RTC memory: survives deep sleep, not a power loss)
    static uint32_t& dropped() {
        static RTC_DATA_ATTR uint32_t count = 0;
        return count;
    }

    static void run(void* arg) {
        StorageTask* self = static_cast<StorageTask*>(arg);
        Pending item;
        for (;;) {
            if (xQueueReceive(self->queue, &item, portMAX_DELAY) != pdTRUE) continue;

            xSemaphoreTake(self->mutex, portMAX_DELAY);
            if (!self->store.record(item.ts, item.sensorId, item.value)) self->failed++;
            xSemaphoreGive(self->mutex);
            self->pending--;
        }
    }
};

#endif // STORAGE_TASK_H
