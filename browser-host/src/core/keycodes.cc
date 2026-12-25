#include "core/keycodes.h"

#include <algorithm>
#include <iterator>

#include "core/protocol.h"

namespace rb {

namespace {

struct Entry {
  std::string_view code;
  KeyMapping mapping;
};

// Sorted by code (evdev+8 for XKB, kVK_* for macOS, US Windows VK).
constexpr Entry kKeys[] = {
    {"AltLeft", {0x12, 64, 0x3A, 0, false, true, false}},
    {"AltRight", {0x12, 108, 0x3D, 0, false, false, true}},
    {"ArrowDown", {0x28, 116, 0x7D, 0xF701}},   {"ArrowLeft", {0x25, 113, 0x7B, 0xF702}},
    {"ArrowRight", {0x27, 114, 0x7C, 0xF703}},  {"ArrowUp", {0x26, 111, 0x7E, 0xF700}},
    {"Backquote", {0xC0, 49, 0x32}},            {"Backslash", {0xDC, 51, 0x2A}},
    {"Backspace", {0x08, 22, 0x33, 0x007F}},    {"BracketLeft", {0xDB, 34, 0x21}},
    {"BracketRight", {0xDD, 35, 0x1E}},         {"CapsLock", {0x14, 66, 0x39}},
    {"Comma", {0xBC, 59, 0x2B}},                {"ContextMenu", {0x5D, 135, 0x6E}},
    {"ControlLeft", {0x11, 37, 0x3B, 0, false, true, false}},
    {"ControlRight", {0x11, 105, 0x3E, 0, false, false, true}},
    {"Delete", {0x2E, 119, 0x75, 0xF728}},      {"Digit0", {0x30, 19, 0x1D}},
    {"Digit1", {0x31, 10, 0x12}},               {"Digit2", {0x32, 11, 0x13}},
    {"Digit3", {0x33, 12, 0x14}},               {"Digit4", {0x34, 13, 0x15}},
    {"Digit5", {0x35, 14, 0x17}},               {"Digit6", {0x36, 15, 0x16}},
    {"Digit7", {0x37, 16, 0x1A}},               {"Digit8", {0x38, 17, 0x1C}},
    {"Digit9", {0x39, 18, 0x19}},               {"End", {0x23, 115, 0x77, 0xF72B}},
    {"Enter", {0x0D, 36, 0x24, 0x000D}},        {"Equal", {0xBB, 21, 0x18}},
    {"Escape", {0x1B, 9, 0x35, 0x001B}},        {"F1", {0x70, 67, 0x7A, 0xF704}},
    {"F10", {0x79, 76, 0x6D, 0xF70D}},          {"F11", {0x7A, 95, 0x67, 0xF70E}},
    {"F12", {0x7B, 96, 0x6F, 0xF70F}},          {"F13", {0x7C, 191, 0x69, 0xF710}},
    {"F14", {0x7D, 192, 0x6B, 0xF711}},         {"F15", {0x7E, 193, 0x71, 0xF712}},
    {"F16", {0x7F, 194, 0x6A, 0xF713}},         {"F17", {0x80, 195, 0x40, 0xF714}},
    {"F18", {0x81, 196, 0x4F, 0xF715}},         {"F19", {0x82, 197, 0x50, 0xF716}},
    {"F2", {0x71, 68, 0x78, 0xF705}},           {"F20", {0x83, 198, 0x5A, 0xF717}},
    {"F21", {0x84, 199, 0xFFFF, 0xF718}},       {"F22", {0x85, 200, 0xFFFF, 0xF719}},
    {"F23", {0x86, 201, 0xFFFF, 0xF71A}},       {"F24", {0x87, 202, 0xFFFF, 0xF71B}},
    {"F3", {0x72, 69, 0x63, 0xF706}},           {"F4", {0x73, 70, 0x76, 0xF707}},
    {"F5", {0x74, 71, 0x60, 0xF708}},           {"F6", {0x75, 72, 0x61, 0xF709}},
    {"F7", {0x76, 73, 0x62, 0xF70A}},           {"F8", {0x77, 74, 0x64, 0xF70B}},
    {"F9", {0x78, 75, 0x65, 0xF70C}},           {"Home", {0x24, 110, 0x73, 0xF729}},
    {"Insert", {0x2D, 118, 0x72, 0xF727}},      {"IntlBackslash", {0xE2, 94, 0x0A}},
    {"KeyA", {0x41, 38, 0x00}},                 {"KeyB", {0x42, 56, 0x0B}},
    {"KeyC", {0x43, 54, 0x08}},                 {"KeyD", {0x44, 40, 0x02}},
    {"KeyE", {0x45, 26, 0x0E}},                 {"KeyF", {0x46, 41, 0x03}},
    {"KeyG", {0x47, 42, 0x05}},                 {"KeyH", {0x48, 43, 0x04}},
    {"KeyI", {0x49, 31, 0x22}},                 {"KeyJ", {0x4A, 44, 0x26}},
    {"KeyK", {0x4B, 45, 0x28}},                 {"KeyL", {0x4C, 46, 0x25}},
    {"KeyM", {0x4D, 58, 0x2E}},                 {"KeyN", {0x4E, 57, 0x2D}},
    {"KeyO", {0x4F, 32, 0x1F}},                 {"KeyP", {0x50, 33, 0x23}},
    {"KeyQ", {0x51, 24, 0x0C}},                 {"KeyR", {0x52, 27, 0x0F}},
    {"KeyS", {0x53, 39, 0x01}},                 {"KeyT", {0x54, 28, 0x11}},
    {"KeyU", {0x55, 30, 0x20}},                 {"KeyV", {0x56, 55, 0x09}},
    {"KeyW", {0x57, 25, 0x0D}},                 {"KeyX", {0x58, 53, 0x07}},
    {"KeyY", {0x59, 29, 0x10}},                 {"KeyZ", {0x5A, 52, 0x06}},
    {"MetaLeft", {0x5B, 133, 0x37, 0, false, true, false}},
    {"MetaRight", {0x5C, 134, 0x36, 0, false, false, true}},
    {"Minus", {0xBD, 20, 0x1B}},                {"NumLock", {0x90, 77, 0x47, 0xF739, true}},
    {"Numpad0", {0x60, 90, 0x52, 0, true}},     {"Numpad1", {0x61, 87, 0x53, 0, true}},
    {"Numpad2", {0x62, 88, 0x54, 0, true}},     {"Numpad3", {0x63, 89, 0x55, 0, true}},
    {"Numpad4", {0x64, 83, 0x56, 0, true}},     {"Numpad5", {0x65, 84, 0x57, 0, true}},
    {"Numpad6", {0x66, 85, 0x58, 0, true}},     {"Numpad7", {0x67, 79, 0x59, 0, true}},
    {"Numpad8", {0x68, 80, 0x5B, 0, true}},     {"Numpad9", {0x69, 81, 0x5C, 0, true}},
    {"NumpadAdd", {0x6B, 86, 0x45, 0, true}},   {"NumpadDecimal", {0x6E, 91, 0x41, 0, true}},
    {"NumpadDivide", {0x6F, 106, 0x4B, 0, true}},
    {"NumpadEnter", {0x0D, 104, 0x4C, 0x0003, true}},
    {"NumpadEqual", {0xBB, 125, 0x51, 0, true}},
    {"NumpadMultiply", {0x6A, 63, 0x43, 0, true}},
    {"NumpadSubtract", {0x6D, 82, 0x4E, 0, true}},
    {"PageDown", {0x22, 117, 0x79, 0xF72D}},    {"PageUp", {0x21, 112, 0x74, 0xF72C}},
    {"Pause", {0x13, 127, 0xFFFF, 0xF730}},     {"Period", {0xBE, 60, 0x2F}},
    {"PrintScreen", {0x2C, 107, 0xFFFF, 0xF72E}},
    {"Quote", {0xDE, 48, 0x27}},                {"ScrollLock", {0x91, 78, 0xFFFF, 0xF72F}},
    {"Semicolon", {0xBA, 47, 0x29}},
    {"ShiftLeft", {0x10, 50, 0x38, 0, false, true, false}},
    {"ShiftRight", {0x10, 62, 0x3C, 0, false, false, true}},
    {"Slash", {0xBF, 61, 0x2C}},                {"Space", {0x20, 65, 0x31}},
    {"Tab", {0x09, 23, 0x30, 0x0009}},
};

}  // namespace

bool LookupKeyCode(std::string_view code, KeyMapping* mapping) {
  const auto* found = std::lower_bound(
      std::begin(kKeys), std::end(kKeys), code,
      [](const Entry& entry, std::string_view value) { return entry.code < value; });
  if (found == std::end(kKeys) || found->code != code) return false;
  *mapping = found->mapping;
  return true;
}

uint32_t CefFlagsFromModifiers(uint32_t modifiers) {
  using namespace protocol;  // NOLINT(google-build-using-namespace)
  constexpr std::pair<uint32_t, uint32_t> kMap[] = {
      {kModifierShift, kCefShiftDown},        {kModifierCtrl, kCefControlDown},
      {kModifierAlt, kCefAltDown},            {kModifierMeta, kCefCommandDown},
      {kModifierCapsLock, kCefCapsLockOn},    {kModifierNumLock, kCefNumLockOn},
      {kModifierLeftButton, kCefLeftMouseButton},
      {kModifierMiddleButton, kCefMiddleMouseButton},
      {kModifierRightButton, kCefRightMouseButton},
  };
  uint32_t flags = 0;
  for (const auto& [mod, cef] : kMap) {
    if ((modifiers & mod) != 0) flags |= cef;
  }
  return flags;
}

}  // namespace rb
