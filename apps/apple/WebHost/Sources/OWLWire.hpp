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
  Encoder& U64(OWLField tag, uint64_t v) { return Put(tag, OWLFieldTypeUInt64, &v, sizeof(v)); }
  Encoder& I64(OWLField tag, int64_t v) { return Put(tag, OWLFieldTypeInt64, &v, sizeof(v)); }
  Encoder& Double(OWLField tag, double v) { return Put(tag, OWLFieldTypeDouble, &v, sizeof(v)); }
  Encoder& Bool(OWLField tag, bool v) {
    const uint8_t b = v ? 1 : 0;
    return Put(tag, OWLFieldTypeBool, &b, 1);
  }
  Encoder& String(OWLField tag, std::string_view v) {
    return Put(tag, OWLFieldTypeString, v.data(), v.size());
  }
  Encoder& Bytes(OWLField tag, const void* data, size_t len) {
    return Put(tag, OWLFieldTypeBytes, data, len);
  }
  const std::vector<uint8_t>& data() const { return data_; }

 private:
  Encoder& Put(OWLField tag, OWLFieldType type, const void* bytes, size_t len) {
    OWLFieldHeader hdr{static_cast<uint16_t>(tag), static_cast<uint8_t>(type), 0,
                       static_cast<uint32_t>(len)};
    const auto* h = reinterpret_cast<const uint8_t*>(&hdr);
    data_.insert(data_.end(), h, h + sizeof(hdr));
    if (len > 0) {
      const auto* b = static_cast<const uint8_t*>(bytes);
      data_.insert(data_.end(), b, b + len);
    }
    return *this;
  }

  std::vector<uint8_t> data_;
};

class Decoder {
 public:
  static std::optional<Decoder> Parse(const uint8_t* data, size_t length) {
    Decoder d;
    size_t offset = 0;
    while (offset < length) {
      if (length - offset < sizeof(OWLFieldHeader)) return std::nullopt;
      OWLFieldHeader hdr;
      std::memcpy(&hdr, data + offset, sizeof(hdr));
      offset += sizeof(hdr);
      if (length - offset < hdr.length) return std::nullopt;
      d.fields_[hdr.tag] = Field{hdr.type, data + offset, hdr.length};
      offset += hdr.length;
    }
    return d;
  }

  std::optional<uint64_t> U64(OWLField tag) const { return Scalar<uint64_t>(tag, OWLFieldTypeUInt64); }
  std::optional<int64_t> I64(OWLField tag) const { return Scalar<int64_t>(tag, OWLFieldTypeInt64); }
  std::optional<double> Double(OWLField tag) const { return Scalar<double>(tag, OWLFieldTypeDouble); }
  std::optional<bool> Bool(OWLField tag) const {
    auto b = Scalar<uint8_t>(tag, OWLFieldTypeBool);
    return b ? std::optional(*b != 0) : std::nullopt;
  }
  std::optional<std::string> String(OWLField tag) const {
    auto it = fields_.find(static_cast<uint16_t>(tag));
    if (it == fields_.end() || it->second.type != OWLFieldTypeString) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(it->second.data), it->second.length);
  }

 private:
  struct Field {
    uint8_t type;
    const uint8_t* data;
    uint32_t length;
  };

  template <typename T>
  std::optional<T> Scalar(OWLField tag, OWLFieldType type) const {
    auto it = fields_.find(static_cast<uint16_t>(tag));
    if (it == fields_.end() || it->second.type != type || it->second.length != sizeof(T)) {
      return std::nullopt;
    }
    T v;
    std::memcpy(&v, it->second.data, sizeof(T));
    return v;
  }

  std::map<uint16_t, Field> fields_;
};

}  // namespace owl
