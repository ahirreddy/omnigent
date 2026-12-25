#include "core/json.h"

#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstdlib>

namespace rb {

namespace {

constexpr int kMaxDepth = 64;

class Parser {
 public:
  Parser(std::string_view text, std::string* error) : text_(text), error_(error) {}

  std::optional<Json> ParseDocument() {
    SkipSpace();
    auto value = ParseValue(0);
    if (!value) return std::nullopt;
    SkipSpace();
    return position_ == text_.size() ? value : Fail("trailing characters after the JSON value");
  }

 private:
  std::nullopt_t Fail(const char* message) {
    if (error_ != nullptr) {
      *error_ = std::string(message) + " at offset " + std::to_string(position_);
    }
    return std::nullopt;
  }

  bool FailBool(const char* message) {
    Fail(message);
    return false;
  }

  void SkipSpace() {
    while (position_ < text_.size()) {
      const char ch = text_[position_];
      if (ch != ' ' && ch != '\t' && ch != '\n' && ch != '\r') return;
      ++position_;
    }
  }

  bool SkipDigits() {
    const size_t start = position_;
    while (position_ < text_.size() && text_[position_] >= '0' && text_[position_] <= '9') {
      ++position_;
    }
    return position_ > start;
  }

  bool Consume(std::string_view literal) {
    if (text_.substr(position_, literal.size()) != literal) return false;
    position_ += literal.size();
    return true;
  }

  std::optional<Json> ParseValue(int depth) {
    if (depth > kMaxDepth) return Fail("JSON nesting is too deep");
    if (position_ >= text_.size()) return Fail("unexpected end of input");
    switch (text_[position_]) {
      case '{': return ParseObject(depth);
      case '[': return ParseArray(depth);
      case '"': {
        std::string value;
        return ParseString(&value) ? std::optional<Json>(std::move(value)) : std::nullopt;
      }
      case 't': return Consume("true") ? std::optional<Json>(true) : Fail("invalid literal");
      case 'f': return Consume("false") ? std::optional<Json>(false) : Fail("invalid literal");
      case 'n': return Consume("null") ? std::optional<Json>(nullptr) : Fail("invalid literal");
      default: return ParseNumber();
    }
  }

  std::optional<Json> ParseObject(int depth) {
    ++position_;
    Json::Object object;
    SkipSpace();
    if (Consume("}")) return Json(std::move(object));
    while (true) {
      SkipSpace();
      if (position_ >= text_.size() || text_[position_] != '"') {
        return Fail("expected an object key");
      }
      std::string key;
      if (!ParseString(&key)) return std::nullopt;
      SkipSpace();
      if (!Consume(":")) return Fail("expected ':'");
      SkipSpace();
      auto value = ParseValue(depth + 1);
      if (!value) return std::nullopt;
      object[std::move(key)] = std::move(*value);
      SkipSpace();
      if (Consume("}")) return Json(std::move(object));
      if (!Consume(",")) return Fail("expected ',' or '}'");
    }
  }

  std::optional<Json> ParseArray(int depth) {
    ++position_;
    Json::Array array;
    SkipSpace();
    if (Consume("]")) return Json(std::move(array));
    while (true) {
      SkipSpace();
      auto value = ParseValue(depth + 1);
      if (!value) return std::nullopt;
      array.push_back(std::move(*value));
      SkipSpace();
      if (Consume("]")) return Json(std::move(array));
      if (!Consume(",")) return Fail("expected ',' or ']'");
    }
  }

  bool ParseHex4(uint32_t* out) {
    if (text_.size() - position_ < 4) return FailBool("truncated \\u escape");
    uint32_t value = 0;
    for (int i = 0; i < 4; ++i) {
      const char ch = text_[position_++];
      value <<= 4;
      if (ch >= '0' && ch <= '9') value |= static_cast<uint32_t>(ch - '0');
      else if (ch >= 'a' && ch <= 'f') value |= static_cast<uint32_t>(ch - 'a' + 10);
      else if (ch >= 'A' && ch <= 'F') value |= static_cast<uint32_t>(ch - 'A' + 10);
      else return FailBool("invalid \\u escape");
    }
    *out = value;
    return true;
  }

  static void AppendUtf8(uint32_t cp, std::string* out) {
    if (cp < 0x80) {
      out->push_back(static_cast<char>(cp));
    } else if (cp < 0x800) {
      out->push_back(static_cast<char>(0xC0 | (cp >> 6)));
      out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
      out->push_back(static_cast<char>(0xE0 | (cp >> 12)));
      out->push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      out->push_back(static_cast<char>(0xF0 | (cp >> 18)));
      out->push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      out->push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

  bool ParseString(std::string* out) {
    ++position_;
    while (position_ < text_.size()) {
      const char ch = text_[position_++];
      if (ch == '"') return true;
      if (static_cast<unsigned char>(ch) < 0x20) {
        return FailBool("unescaped control character in string");
      }
      if (ch != '\\') {
        out->push_back(ch);
        continue;
      }
      if (position_ >= text_.size()) break;
      const char escape = text_[position_++];
      switch (escape) {
        case '"': case '\\': case '/': out->push_back(escape); break;
        case 'b': out->push_back('\b'); break;
        case 'f': out->push_back('\f'); break;
        case 'n': out->push_back('\n'); break;
        case 'r': out->push_back('\r'); break;
        case 't': out->push_back('\t'); break;
        case 'u': {
          uint32_t cp = 0;
          if (!ParseHex4(&cp)) return false;
          if (cp >= 0xD800 && cp <= 0xDBFF) {
            uint32_t low = 0;
            if (!Consume("\\u") || !ParseHex4(&low) || low < 0xDC00 || low > 0xDFFF) {
              return FailBool("unpaired UTF-16 surrogate");
            }
            cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
          } else if (cp >= 0xDC00 && cp <= 0xDFFF) {
            return FailBool("unpaired UTF-16 surrogate");
          }
          AppendUtf8(cp, out);
          break;
        }
        default: return FailBool("invalid escape");
      }
    }
    return FailBool("unterminated string");
  }

  std::optional<Json> ParseNumber() {
    const size_t start = position_;
    bool integral = true;
    Consume("-");
    if (position_ >= text_.size() || text_[position_] < '0' || text_[position_] > '9') {
      return Fail("invalid value");
    }
    if (text_[position_] == '0') ++position_;
    else SkipDigits();
    if (Consume(".")) {
      integral = false;
      if (!SkipDigits()) return Fail("expected digits after '.'");
    }
    if (Consume("e") || Consume("E")) {
      integral = false;
      if (!Consume("+")) Consume("-");
      if (!SkipDigits()) return Fail("expected exponent digits");
    }
    const std::string literal(text_.substr(start, position_ - start));
    char* end = nullptr;
    if (integral) {
      errno = 0;
      const long long value = std::strtoll(literal.c_str(), &end, 10);
      if (errno == 0 && end == literal.c_str() + literal.size()) {
        return Json(static_cast<int64_t>(value));
      }
    }
    const double value = std::strtod(literal.c_str(), &end);
    if (end != literal.c_str() + literal.size() || !std::isfinite(value)) {
      return Fail("number out of range");
    }
    return Json(value);
  }

  std::string_view text_;
  std::string* error_;
  size_t position_ = 0;
};

}  // namespace

void AppendJsonString(std::string_view text, std::string* out) {
  out->push_back('"');
  for (const char ch : text) {
    const auto byte = static_cast<unsigned char>(ch);
    switch (ch) {
      case '"': out->append("\\\""); break;
      case '\\': out->append("\\\\"); break;
      case '\n': out->append("\\n"); break;
      case '\r': out->append("\\r"); break;
      case '\t': out->append("\\t"); break;
      case '\b': out->append("\\b"); break;
      case '\f': out->append("\\f"); break;
      default:
        if (byte < 0x20) {
          char escaped[8];
          std::snprintf(escaped, sizeof(escaped), "\\u%04x", byte);
          out->append(escaped);
        } else {
          out->push_back(ch);
        }
    }
  }
  out->push_back('"');
}

std::optional<Json> Json::Parse(std::string_view text, std::string* error) {
  return Parser(text, error).ParseDocument();
}

std::optional<int64_t> Json::as_integer() const {
  if (type_ != Type::kNumber) return std::nullopt;
  if (is_integer_) return integer_;
  if (std::floor(number_) == number_ && std::fabs(number_) < 9.007199254740992e15) {
    return static_cast<int64_t>(number_);
  }
  return std::nullopt;
}

const Json::Array& Json::as_array() const {
  static const Array kEmpty;
  return array_ ? *array_ : kEmpty;
}

const Json::Object& Json::as_object() const {
  static const Object kEmpty;
  return object_ ? *object_ : kEmpty;
}

const Json* Json::Find(std::string_view key) const {
  if (type_ != Type::kObject || !object_) return nullptr;
  auto found = object_->find(std::string(key));
  return found == object_->end() ? nullptr : &found->second;
}

std::optional<std::string> Json::GetString(std::string_view key) const {
  const Json* value = Find(key);
  return value && value->is_string() ? std::optional(value->as_string()) : std::nullopt;
}

std::optional<double> Json::GetNumber(std::string_view key) const {
  const Json* value = Find(key);
  return value && value->is_number() ? std::optional(value->as_double()) : std::nullopt;
}

std::optional<int64_t> Json::GetInteger(std::string_view key) const {
  const Json* value = Find(key);
  return value ? value->as_integer() : std::nullopt;
}

std::optional<bool> Json::GetBool(std::string_view key) const {
  const Json* value = Find(key);
  return value && value->is_bool() ? std::optional(value->as_bool()) : std::nullopt;
}

Json& Json::Set(std::string key, Json value) {
  if (type_ != Type::kObject) *this = MakeObject();
  if (object_.use_count() > 1) object_ = std::make_shared<Object>(*object_);
  (*object_)[std::move(key)] = std::move(value);
  return *this;
}

Json& Json::Push(Json value) {
  if (type_ != Type::kArray) *this = MakeArray();
  if (array_.use_count() > 1) array_ = std::make_shared<Array>(*array_);
  array_->push_back(std::move(value));
  return *this;
}

bool Json::operator==(const Json& other) const {
  if (type_ != other.type_) return false;
  switch (type_) {
    case Type::kNull: return true;
    case Type::kBool: return bool_ == other.bool_;
    case Type::kNumber:
      return (is_integer_ && other.is_integer_) ? integer_ == other.integer_
                                                : number_ == other.number_;
    case Type::kString: return string_ == other.string_;
    case Type::kArray: return as_array() == other.as_array();
    case Type::kObject: return as_object() == other.as_object();
  }
  return false;
}

std::string Json::Dump() const {
  std::string out;
  DumpTo(&out);
  return out;
}

void Json::DumpTo(std::string* out) const {
  switch (type_) {
    case Type::kNull: out->append("null"); return;
    case Type::kBool: out->append(bool_ ? "true" : "false"); return;
    case Type::kNumber: {
      if (is_integer_) {
        out->append(std::to_string(integer_));
        return;
      }
      if (std::floor(number_) == number_ && std::fabs(number_) < 1e15) {
        out->append(std::to_string(static_cast<int64_t>(number_)));
        return;
      }
      char buffer[32];
      std::snprintf(buffer, sizeof(buffer), "%.17g", number_);
      out->append(buffer);
      return;
    }
    case Type::kString: AppendJsonString(string_, out); return;
    case Type::kArray: {
      out->push_back('[');
      bool first = true;
      for (const Json& item : as_array()) {
        if (!first) out->push_back(',');
        first = false;
        item.DumpTo(out);
      }
      out->push_back(']');
      return;
    }
    case Type::kObject: {
      out->push_back('{');
      bool first = true;
      for (const auto& [key, value] : as_object()) {
        if (!first) out->push_back(',');
        first = false;
        AppendJsonString(key, out);
        out->push_back(':');
        value.DumpTo(out);
      }
      out->push_back('}');
      return;
    }
  }
}

}  // namespace rb
