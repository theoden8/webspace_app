#ifndef RUNNER_EGRESS_RELAY_C_H_
#define RUNNER_EGRESS_RELAY_C_H_

// The egress relay (egress_relay_core.h) as C, for a runner that cannot call
// C++: the macOS one, from Swift through its bridging header.

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ws_egress_relay ws_egress_relay;

bool ws_egress_can_bind_device(void);

// A relay every caller of which presents [secret], or NULL with [error] (at
// most [error_size] bytes, NUL-terminated) saying why.
ws_egress_relay* ws_egress_relay_start(const char* secret, char* error,
                                       size_t error_size);
const char* ws_egress_relay_host(const ws_egress_relay* relay);
int ws_egress_relay_port(const ws_egress_relay* relay);

// Ends the relay and every connection it carried, and frees it.
void ws_egress_relay_stop(ws_egress_relay* relay);

typedef void (*ws_egress_link_visitor)(void* context, const char* name,
                                       bool up, bool loopback,
                                       const char* const* addresses,
                                       size_t count);

// Calls [visit] once for each interface present now.
void ws_egress_links(ws_egress_link_visitor visit, void* context);

#ifdef __cplusplus
}
#endif

#endif  // RUNNER_EGRESS_RELAY_C_H_
