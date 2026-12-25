#include "core/h264.h"

#include <cstring>

namespace rb {

namespace {

constexpr uint8_t kStartCode[4] = {0, 0, 0, 1};

void AppendNal(const uint8_t* data, size_t size, std::vector<uint8_t>* out) {
  out->insert(out->end(), kStartCode, kStartCode + 4);
  out->insert(out->end(), data, data + size);
}

uint32_t Be24(const uint8_t* d) {
  return (static_cast<uint32_t>(d[0]) << 16) | (static_cast<uint32_t>(d[1]) << 8) | d[2];
}

}  // namespace

std::vector<NalUnit> SplitAnnexB(const uint8_t* data, size_t size) {
  std::vector<NalUnit> units;
  size_t i = 0, start = SIZE_MAX;
  while (i + 3 <= size) {
    if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) {
      if (start != SIZE_MAX) {
        size_t end = i;
        while (end > start && data[end - 1] == 0) --end;
        units.push_back({data + start, end - start});
      }
      i += 3;
      start = i;
      continue;
    }
    ++i;
  }
  if (start != SIZE_MAX && start < size) units.push_back({data + start, size - start});
  return units;
}

bool ContainsIdr(const uint8_t* data, size_t size) {
  for (const NalUnit& unit : SplitAnnexB(data, size)) {
    if (unit.type() == kNalIdr) return true;
  }
  return false;
}

void FlvDemuxer::Append(const uint8_t* data, size_t size) {
  if (!error_.empty()) return;
  buffer_.insert(buffer_.end(), data, data + size);
  while (error_.empty()) {
    const size_t available = buffer_.size() - offset_;
    const uint8_t* cursor = buffer_.data() + offset_;
    if (!header_done_) {
      if (available < 13) break;
      if (std::memcmp(cursor, "FLV", 3) != 0) {
        error_ = "the encoder output is not FLV";
        break;
      }
      const uint32_t header_size = (static_cast<uint32_t>(cursor[5]) << 24) |
                                   (static_cast<uint32_t>(cursor[6]) << 16) |
                                   (static_cast<uint32_t>(cursor[7]) << 8) | cursor[8];
      if (available < header_size + 4) break;
      offset_ += header_size + 4;
      header_done_ = true;
      continue;
    }
    if (available < 11) break;
    const uint8_t type = cursor[0] & 0x1F;
    const uint32_t data_size = Be24(cursor + 1);
    const uint32_t timestamp = Be24(cursor + 4) | (static_cast<uint32_t>(cursor[7]) << 24);
    if (available < 11 + static_cast<size_t>(data_size) + 4) break;
    if (!ParseTag(type, cursor + 11, data_size, timestamp)) break;
    offset_ += 11 + static_cast<size_t>(data_size) + 4;
  }
  if (offset_ > 0 && offset_ == buffer_.size()) {
    buffer_.clear();
    offset_ = 0;
  } else if (offset_ > (1u << 20)) {
    buffer_.erase(buffer_.begin(), buffer_.begin() + static_cast<std::ptrdiff_t>(offset_));
    offset_ = 0;
  }
}

bool FlvDemuxer::ParseTag(uint8_t type, const uint8_t* data, size_t size, uint32_t timestamp) {
  if (type != 9) return true;
  if (size < 5) {
    error_ = "short FLV video tag";
    return false;
  }
  const uint8_t codec = data[0] & 0x0F;
  if (codec != 7) {
    error_ = "FLV video tag is not AVC (codec " + std::to_string(codec) + ")";
    return false;
  }
  const bool flv_keyframe = (data[0] >> 4) == 1;
  const uint8_t packet_type = data[1];
  const uint8_t* payload = data + 5;
  const size_t payload_size = size - 5;
  if (packet_type == 0) return ParseSequenceHeader(payload, payload_size);
  if (packet_type == 2) return true;
  if (packet_type != 1) {
    error_ = "unknown AVC packet type " + std::to_string(packet_type);
    return false;
  }
  AccessUnit unit;
  unit.flv_timestamp_ms = timestamp;
  bool has_sps = false, has_idr = false;
  std::vector<uint8_t> nals;
  size_t i = 0;
  while (i < payload_size) {
    if (payload_size - i < static_cast<size_t>(length_size_)) {
      error_ = "truncated AVC NAL length";
      return false;
    }
    size_t length = 0;
    for (int b = 0; b < length_size_; ++b) length = (length << 8) | payload[i + static_cast<size_t>(b)];
    i += static_cast<size_t>(length_size_);
    if (length == 0 || payload_size - i < length) {
      error_ = "invalid AVC NAL length";
      return false;
    }
    const uint8_t nal_type = payload[i] & 0x1F;
    has_sps |= nal_type == kNalSps;
    has_idr |= nal_type == kNalIdr;
    AppendNal(payload + i, length, &nals);
    i += length;
  }
  unit.keyframe = has_idr || (flv_keyframe && has_sps);
  if (has_idr && !has_sps) {
    if (sps_.empty() || pps_.empty()) {
      error_ = "an IDR arrived before the AVC sequence header";
      return false;
    }
    AppendNal(sps_.data(), sps_.size(), &unit.annexb);
    AppendNal(pps_.data(), pps_.size(), &unit.annexb);
  }
  unit.annexb.insert(unit.annexb.end(), nals.begin(), nals.end());
  ready_.push_back(std::move(unit));
  return true;
}

bool FlvDemuxer::ParseSequenceHeader(const uint8_t* data, size_t size) {
  if (size < 7 || data[0] != 1) {
    error_ = "malformed AVC sequence header";
    return false;
  }
  length_size_ = (data[4] & 0x03) + 1;
  size_t i = 5;
  auto read_set = [&](int count, std::vector<uint8_t>* first, const char* label) {
    for (int c = 0; c < count; ++c) {
      if (size - i < 2) {
        error_ = std::string("truncated ") + label + " in the AVC sequence header";
        return false;
      }
      const size_t len = (static_cast<size_t>(data[i]) << 8) | data[i + 1];
      i += 2;
      if (size - i < len) {
        error_ = std::string("truncated ") + label + " in the AVC sequence header";
        return false;
      }
      if (c == 0) first->assign(data + i, data + i + len);
      i += len;
    }
    return true;
  };
  if (!read_set(data[i++] & 0x1F, &sps_, "SPS")) return false;
  if (size - i < 1) {
    error_ = "missing PPS in the AVC sequence header";
    return false;
  }
  return read_set(data[i++], &pps_, "PPS");
}

std::vector<AccessUnit> FlvDemuxer::TakeAccessUnits() {
  std::vector<AccessUnit> out;
  out.swap(ready_);
  return out;
}

}  // namespace rb
