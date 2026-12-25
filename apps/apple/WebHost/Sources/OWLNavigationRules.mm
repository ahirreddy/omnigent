#include "OWLNavigationRules.hpp"

#include <arpa/inet.h>

#include <algorithm>
#include <array>
#include <cctype>
#include <cstring>

#include "include/cef_parser.h"

namespace owl {

namespace {

std::string Lowercase(std::string s) {
  std::transform(s.begin(), s.end(), s.begin(),
                 [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return s;
}

std::string NormalizedPattern(std::string p) {
  p = Lowercase(std::move(p));
  if (p.rfind("*.", 0) == 0) p.erase(0, 2);
  else if (p.rfind('.', 0) == 0) p.erase(0, 1);
  return p;
}

bool ReadStrings(CefRefPtr<CefDictionaryValue> object, const char* key,
                 std::vector<std::string>* out, std::string* error) {
  if (!object->HasKey(key)) return true;
  CefRefPtr<CefListValue> list = object->GetList(key);
  if (!list) {
    *error = std::string("\"") + key + "\" must be an array of strings.";
    return false;
  }
  for (size_t i = 0; i < list->GetSize(); ++i) {
    if (list->GetType(i) != VTYPE_STRING) {
      *error = std::string("\"") + key + "\" must contain only strings.";
      return false;
    }
    out->push_back(list->GetString(i).ToString());
  }
  return true;
}

bool IsPrivateIPv4(const std::array<uint8_t, 4>& o) {
  const uint8_t a = o[0], b = o[1], c = o[2];
  return a == 0 || a == 10 || a == 127 || a >= 224 || (a == 100 && b >= 64 && b <= 127) ||
         (a == 169 && b == 254) || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) ||
         (a == 192 && b == 0 && (c == 0 || c == 2)) || (a == 198 && (b == 18 || b == 19)) ||
         (a == 198 && b == 51 && c == 100) || (a == 203 && b == 0 && c == 113);
}

bool ParseIPv4(const std::string& host, std::array<uint8_t, 4>* octets) {
  in_addr addr{};
  if (inet_pton(AF_INET, host.c_str(), &addr) != 1) return false;
  std::memcpy(octets->data(), &addr.s_addr, 4);
  return true;
}

bool ParseIPv6(const std::string& host, std::array<uint8_t, 16>* bytes) {
  const std::string bare =
      (host.size() >= 2 && host.front() == '[' && host.back() == ']') ? host.substr(1, host.size() - 2)
                                                                      : host;
  in6_addr addr{};
  if (inet_pton(AF_INET6, bare.c_str(), &addr) != 1) return false;
  std::memcpy(bytes->data(), &addr, 16);
  return true;
}

bool IsPrivateIPv6(const std::array<uint8_t, 16>& b) {
  if (std::all_of(b.begin(), b.begin() + 10, [](uint8_t v) { return v == 0; }) && b[10] == 0xff &&
      b[11] == 0xff) {
    return IsPrivateIPv4({b[12], b[13], b[14], b[15]});
  }
  return (b[0] & 0xe0) != 0x20 || (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0d && b[3] == 0xb8);
}

}  // namespace

bool HostMatches(const std::string& host, const std::string& pattern) {
  const std::string norm = NormalizedPattern(pattern);
  if (norm.empty()) return false;
  const std::string lower = Lowercase(host);
  return lower == norm ||
         (lower.size() > norm.size() &&
          lower.compare(lower.size() - norm.size(), norm.size(), norm) == 0 &&
          lower[lower.size() - norm.size() - 1] == '.');
}

bool IsLoopbackHost(const std::string& host) {
  const std::string lower = Lowercase(host);
  if (lower == "localhost" || HostMatches(lower, "localhost")) return true;
  std::array<uint8_t, 4> v4{};
  if (ParseIPv4(lower, &v4)) return v4[0] == 127;
  std::array<uint8_t, 16> v6{};
  return ParseIPv6(lower, &v6) &&
         std::all_of(v6.begin(), v6.begin() + 15, [](uint8_t v) { return v == 0; }) && v6[15] == 1;
}

bool IsPrivateAddressLiteral(const std::string& host) {
  std::array<uint8_t, 4> v4{};
  if (ParseIPv4(host, &v4)) return IsPrivateIPv4(v4);
  std::array<uint8_t, 16> v6{};
  return ParseIPv6(host, &v6) && IsPrivateIPv6(v6);
}

bool NavigationRules::Parse(const std::string& json, NavigationRules* out, std::string* error) {
  NavigationRules rules;
  if (json.empty()) {
    *out = rules;
    return true;
  }
  CefRefPtr<CefValue> value = CefParseJSON(json, JSON_PARSER_RFC);
  if (!value || value->GetType() != VTYPE_DICTIONARY) {
    *error = "Navigation rules must be a JSON object.";
    return false;
  }
  CefRefPtr<CefDictionaryValue> obj = value->GetDictionary();
  std::vector<std::string> schemes;
  if (!ReadStrings(obj, "schemes", &schemes, error) ||
      !ReadStrings(obj, "allow", &rules.allow, error) ||
      !ReadStrings(obj, "deny", &rules.deny, error)) {
    return false;
  }
  for (const std::string& s : schemes) rules.schemes.insert(Lowercase(s));
  rules.block_private_addresses = obj->HasKey("blockPrivateAddresses") && obj->GetBool("blockPrivateAddresses");
  rules.allow_loopback = obj->HasKey("allowLoopback") && obj->GetBool("allowLoopback");
  rules.enabled = true;
  *out = rules;
  return true;
}

std::string NavigationRules::Check(const std::string& url) const {
  if (!enabled || url == "about:blank" || url == "about:srcdoc") return "";
  CefURLParts parts;
  if (!CefParseURL(url, parts)) return "The URL could not be parsed.";
  const std::string scheme = Lowercase(CefString(&parts.scheme).ToString());
  const std::string host = Lowercase(CefString(&parts.host).ToString());
  if (!schemes.empty() && schemes.count(scheme) == 0) {
    return "The scheme \"" + scheme + "\" is not allowed.";
  }
  for (const std::string& p : deny) {
    if (HostMatches(host, p)) return "The host " + host + " is on the deny list.";
  }
  const bool loopback = IsLoopbackHost(host);
  if (loopback && !allow_loopback && block_private_addresses) return "Loopback hosts are not allowed.";
  if (!loopback && block_private_addresses && IsPrivateAddressLiteral(host)) {
    return "The private address " + host + " is not allowed.";
  }
  if (!allow.empty()) {
    if (loopback && allow_loopback) return "";
    for (const std::string& p : allow) {
      if (HostMatches(host, p)) return "";
    }
    return "The host " + host + " is not on the allow list.";
  }
  return "";
}

}  // namespace owl
