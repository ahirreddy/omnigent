// Encoder and decoder for OWL payloads (owl_protocol.h). Host side only.
#pragma once
#include <cstdint>
#include <cstring>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <vector>
#include "owl_protocol.h"

static_assert(__BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__, "The OWL wire format is little-endian.");

namespace owl {

class Encoder {
 public:
  Encoder& U64(OWLField t, uint64_t v) { return Put(t, OWLFieldTypeUInt64, &v, sizeof(v)); }
  Encoder& I64(OWLField t, int64_t v) { return Put(t, OWLFieldTypeInt64, &v, sizeof(v)); }
  Encoder& Double(OWLField t, double v) { return Put(t, OWLFieldTypeDouble, &v, sizeof(v)); }
  Encoder& Bool(OWLField t, bool v) { const uint8_t b = v ? 1 : 0; return Put(t, OWLFieldTypeBool, &b, 1); }
  Encoder& String(OWLField t, std::string_view v) { return Put(t, OWLFieldTypeString, v.data(), v.size()); }
  Encoder& Bytes(OWLField t, const void* d, size_t n) { return Put(t, OWLFieldTypeBytes, d, n); }
  const std::vector<uint8_t>& data() const { return data_; }
 private:
  Encoder& Put(OWLField t, OWLFieldType type, const void* bytes, size_t len) {
    OWLFieldHeader hdr{static_cast<uint16_t>(t), static_cast<uint8_t>(type), 0, static_cast<uint32_t>(len)};
    const auto* h = reinterpret_cast<const uint8_t*>(&hdr);
    data_.insert(data_.end(), h, h + sizeof(hdr));
    if (len > 0) { const auto* b = static_cast<const uint8_t*>(bytes); data_.insert(data_.end(), b, b + len); }
    return *this;
  }
  std::vector<uint8_t> data_;
};

class Decoder {
 public:
  static std::optional<Decoder> Parse(const uint8_t* data, size_t length) {
    Decoder d;
    for (size_t off = 0; off < length;) {
      if (length - off < sizeof(OWLFieldHeader)) return std::nullopt;
      OWLFieldHeader hdr;
      std::memcpy(&hdr, data + off, sizeof(hdr));
      off += sizeof(hdr);
      if (length - off < hdr.length) return std::nullopt;
      d.fields_[hdr.tag] = Field{hdr.type, data + off, hdr.length};
      off += hdr.length;
    }
    return d;
  }
  std::optional<uint64_t> U64(OWLField t) const { return Scalar<uint64_t>(t, OWLFieldTypeUInt64); }
  std::optional<int64_t> I64(OWLField t) const { return Scalar<int64_t>(t, OWLFieldTypeInt64); }
  std::optional<double> Double(OWLField t) const { return Scalar<double>(t, OWLFieldTypeDouble); }
  std::optional<bool> Bool(OWLField t) const { auto b = Scalar<uint8_t>(t, OWLFieldTypeBool); return b ? std::optional(*b != 0) : std::nullopt; }
  std::optional<std::string> String(OWLField t) const {
    auto it = fields_.find(static_cast<uint16_t>(t));
    if (it == fields_.end() || it->second.type != OWLFieldTypeString) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(it->second.data), it->second.length);
  }
 private:
  struct Field { uint8_t type; const uint8_t* data; uint32_t length; };
  template <typename T>
  std::optional<T> Scalar(OWLField t, OWLFieldType type) const {
    auto it = fields_.find(static_cast<uint16_t>(t));
    if (it == fields_.end() || it->second.type != type || it->second.length != sizeof(T)) return std::nullopt;
    T v;
    std::memcpy(&v, it->second.data, sizeof(T));
    return v;
  }
  std::map<uint16_t, Field> fields_;
};

}  // namespace owl
