#ifndef I_MESSAGE_POSTER_H
#define I_MESSAGE_POSTER_H

#include <stddef.h>

// Posts a JSON document to a server resource (`status`, `sensors`). CoAP on the board.
class IMessagePoster {
public:
    virtual ~IMessagePoster() = default;
    // False if the server could not be reached or did not confirm
    virtual bool post(const char* path, const char* json, size_t len) = 0;
};

#endif // I_MESSAGE_POSTER_H
