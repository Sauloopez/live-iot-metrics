#ifndef GATEWAY_OUTBOX_H
#define GATEWAY_OUTBOX_H

#include <stddef.h>
#include <string.h>
#include <deque>
#include <string>
#include "../../shared/domain/repositories/IMessagePoster.h"

// Messages a LoRa gateway node posts to the server for its field nodes (`status`, `sensors`),
// kept until the server confirms them. In RAM: a status is replaced by the next one anyway,
// and a field node announces its sensors again when it powers on.
//
// Only the newest status of each field node is kept. When full, the oldest message goes.
class GatewayOutbox {
public:
    static const size_t CAPACITY = 64;

    void add(const char* path, const uint8_t origin[6], const std::string& json) {
        if (strcmp(path, "status") == 0) {
            for (auto it = messages.begin(); it != messages.end(); ++it) {
                if (it->path == "status" && memcmp(it->origin, origin, 6) == 0) {
                    messages.erase(it);
                    break;
                }
            }
        }
        if (messages.size() == CAPACITY) {
            messages.pop_front();
            dropped++;
        }
        Message m;
        m.path = path;
        memcpy(m.origin, origin, 6);
        m.json = json;
        messages.push_back(m);
    }

    // Posts in arrival order; stops at the first failure (no network) and keeps the rest
    size_t flush(IMessagePoster& poster) {
        size_t sent = 0;
        while (!messages.empty()) {
            const Message& m = messages.front();
            if (!poster.post(m.path.c_str(), m.json.c_str(), m.json.size())) break;
            messages.pop_front();
            sent++;
        }
        return sent;
    }

    size_t size() const { return messages.size(); }
    size_t droppedMessages() const { return dropped; }

private:
    struct Message {
        std::string path;
        uint8_t origin[6];
        std::string json;
    };
    std::deque<Message> messages;
    size_t dropped = 0;
};

#endif // GATEWAY_OUTBOX_H
