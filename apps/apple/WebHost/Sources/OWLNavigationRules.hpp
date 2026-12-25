// Declarative navigation rules (SetNavigationRules), enforced in OnBeforeBrowse.
#pragma once
#include <set>
#include <string>
#include <vector>

namespace owl {

struct NavigationRules {
  bool enabled = false, block_private_addresses = false, allow_loopback = false;
  std::set<std::string> schemes;
  std::vector<std::string> allow, deny;
  static bool Parse(const std::string& json, NavigationRules* out, std::string* error);
  std::string Check(const std::string& url) const;
};

std::string Lowercase(std::string s);
bool HostMatches(const std::string& host, const std::string& pattern);
bool IsLoopbackHost(const std::string& host);
bool IsPrivateAddressLiteral(const std::string& host);

}  // namespace owl
