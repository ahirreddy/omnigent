// JSON helpers for structured 1.1+ OWL fields, built on CEF value types.
#pragma once

#include <string>
#include <vector>

#include "include/cef_parser.h"
#include "include/cef_values.h"

namespace owl {

inline std::string WriteJSON(CefRefPtr<CefDictionaryValue> object) {
  CefRefPtr<CefValue> v = CefValue::Create();
  v->SetDictionary(object);
  return CefWriteJSON(v, JSON_WRITER_DEFAULT).ToString();
}

inline std::string WriteJSON(CefRefPtr<CefListValue> list) {
  CefRefPtr<CefValue> v = CefValue::Create();
  v->SetList(list);
  return CefWriteJSON(v, JSON_WRITER_DEFAULT).ToString();
}

inline CefRefPtr<CefListValue> StringList(const std::vector<std::string>& strings) {
  CefRefPtr<CefListValue> list = CefListValue::Create();
  for (size_t i = 0; i < strings.size(); ++i) list->SetString(i, strings[i]);
  return list;
}

inline bool ParseStringList(const std::string& json, std::vector<std::string>* out) {
  CefRefPtr<CefValue> v = CefParseJSON(json, JSON_PARSER_RFC);
  if (!v || v->GetType() != VTYPE_LIST) return false;
  CefRefPtr<CefListValue> list = v->GetList();
  for (size_t i = 0; i < list->GetSize(); ++i) {
    if (list->GetType(i) != VTYPE_STRING) return false;
    out->push_back(list->GetString(i).ToString());
  }
  return true;
}

inline CefRefPtr<CefDictionaryValue> ParseObject(const std::string& json) {
  CefRefPtr<CefValue> v = CefParseJSON(json, JSON_PARSER_RFC);
  return (v && v->GetType() == VTYPE_DICTIONARY) ? v->GetDictionary() : nullptr;
}

}  // namespace owl
