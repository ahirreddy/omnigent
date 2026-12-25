// JSON and binary value helpers for structured 1.1+ OWL fields, built on CEF value types.
#pragma once
#include <cstdint>
#include <string>
#include <vector>
#include "include/cef_parser.h"
#include "include/cef_values.h"

namespace owl {

inline std::string WriteJSON(CefRefPtr<CefDictionaryValue> obj) {
  auto v = CefValue::Create(); v->SetDictionary(obj);
  return CefWriteJSON(v, JSON_WRITER_DEFAULT).ToString();
}
inline std::string WriteJSON(CefRefPtr<CefListValue> list) {
  auto v = CefValue::Create(); v->SetList(list);
  return CefWriteJSON(v, JSON_WRITER_DEFAULT).ToString();
}
inline CefRefPtr<CefListValue> StringList(const std::vector<std::string>& strings) {
  auto list = CefListValue::Create();
  for (size_t i = 0; i < strings.size(); ++i) list->SetString(i, strings[i]);
  return list;
}
inline bool ParseStringList(const std::string& json, std::vector<std::string>* out) {
  auto v = CefParseJSON(json, JSON_PARSER_RFC);
  if (!v || v->GetType() != VTYPE_LIST) return false;
  auto list = v->GetList();
  for (size_t i = 0; i < list->GetSize(); ++i) {
    if (list->GetType(i) != VTYPE_STRING) return false;
    out->push_back(list->GetString(i).ToString());
  }
  return true;
}
inline CefRefPtr<CefDictionaryValue> ParseObject(const std::string& json) {
  auto v = CefParseJSON(json, JSON_PARSER_RFC);
  return (v && v->GetType() == VTYPE_DICTIONARY) ? v->GetDictionary() : nullptr;
}
inline std::vector<uint8_t> BinaryBytes(CefRefPtr<CefBinaryValue> bin) {
  if (!bin || bin->GetSize() == 0) return {};
  std::vector<uint8_t> bytes(bin->GetSize());
  bin->GetData(bytes.data(), bytes.size(), 0);
  return bytes;
}

}  // namespace owl
