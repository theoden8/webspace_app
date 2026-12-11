#include "egress_relay_c.h"

#include <cstring>
#include <memory>
#include <string>
#include <vector>

#include "egress_relay_core.h"

struct ws_egress_relay {
  std::unique_ptr<egress::Relay> relay;
};

bool ws_egress_can_bind_device(void) { return egress::CanBindDevice(); }

ws_egress_relay* ws_egress_relay_start(const char* secret, char* error,
                                       size_t error_size) {
  std::string why;
  auto relay = egress::Relay::Start(secret == nullptr ? "" : secret, &why);
  if (!relay) {
    if (error != nullptr && error_size > 0) {
      std::strncpy(error, why.c_str(), error_size - 1);
      error[error_size - 1] = '\0';
    }
    return nullptr;
  }
  return new ws_egress_relay{std::move(relay)};
}

const char* ws_egress_relay_host(const ws_egress_relay* relay) {
  return relay->relay->host().c_str();
}

int ws_egress_relay_port(const ws_egress_relay* relay) {
  return relay->relay->port();
}

void ws_egress_relay_stop(ws_egress_relay* relay) {
  if (relay == nullptr) return;
  relay->relay->Stop();
  delete relay;
}

void ws_egress_links(ws_egress_link_visitor visit, void* context) {
  for (const auto& link : egress::Links()) {
    std::vector<const char*> addresses;
    for (const auto& a : link.addresses) addresses.push_back(a.c_str());
    visit(context, link.name.c_str(), link.up, link.loopback,
          addresses.data(), addresses.size());
  }
}
