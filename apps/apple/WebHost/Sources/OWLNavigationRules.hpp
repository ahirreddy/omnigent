// Declarative navigation rules (SetNavigationRules), enforced in OnBeforeBrowse.
#pragma once

#include <set>
#include <string>
#include <vector>

namespace owl {

struct NavigationRules {
  bool enabled = false;
  std::set<std::string> schemes;
  std::vector<std::string> allow;
  std::vector<std::string> deny;
  bool block_private_addresses = false;
  bool allow_loopback = false;

  static bool Parse(const std::string& json, NavigationRules* out, std::string* error);
  std::string Check(const std::string& url) const;
};

bool HostMatches(const std::string& host, const std::string& pattern);
bool IsLoopbackHost(const std::string& host);
bool IsPrivateAddressLiteral(const std::string& host);

}  // namespace owl
