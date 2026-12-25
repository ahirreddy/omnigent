#include "core/options.h"

#include <cstdlib>

#include "core/protocol.h"

namespace rb {

namespace {

bool ParseInt(const std::string& text, int min_v, int max_v, int* out) {
  if (text.empty()) return false;
  char* end = nullptr;
  const long value = std::strtol(text.c_str(), &end, 10);
  if (*end != '\0' || value < min_v || value > max_v) return false;
  *out = static_cast<int>(value);
  return true;
}

}  // namespace

const char* HostUsage() {
  return "usage: omnigent-browser-host [--profile NAME] [--data-dir D] [--profile-dir P]\n"
         "         [--socket S] [--cdp-port N] [--encoder PATH] [--headless-mode ozone|xvfb]\n"
         "         [--idle-exit-seconds N] [--no-sandbox] [--encoder-threads N]\n"
         "         [--record-dir DIR] [--idle-frame-rate N]\n";
}

bool ParseHostOptions(const std::vector<std::string>& arguments,
                      const std::string& environment_data_dir, const std::string& home,
                      HostOptions* options, std::string* error) {
  const std::pair<const char*, std::string HostOptions::*> string_flags[] = {
      {"--profile", &HostOptions::profile},     {"--data-dir", &HostOptions::data_dir},
      {"--profile-dir", &HostOptions::profile_dir}, {"--socket", &HostOptions::socket_path},
      {"--encoder", &HostOptions::encoder},     {"--record-dir", &HostOptions::record_dir},
  };
  struct IntFlag {
    const char* name;
    int HostOptions::* field;
    int min_v, max_v;
    const char* err;
  };
  const IntFlag int_flags[] = {
      {"--idle-exit-seconds", &HostOptions::idle_exit_seconds, 0, 86400 * 365,
       "--idle-exit-seconds must be a non-negative integer"},
      {"--idle-frame-rate", &HostOptions::idle_frame_rate, 1, 60, "--idle-frame-rate must be 1-60"},
      {"--encoder-threads", &HostOptions::encoder_threads, 1, 64, "--encoder-threads must be 1-64"},
  };

  for (size_t i = 0; i < arguments.size(); ++i) {
    std::string flag = arguments[i], value;
    bool has_value = false;
    if (const size_t eq = flag.find('='); flag.rfind("--", 0) == 0 && eq != std::string::npos) {
      value = flag.substr(eq + 1);
      flag = flag.substr(0, eq);
      has_value = true;
    }
    auto take_value = [&]() -> bool {
      if (has_value) return true;
      if (i + 1 >= arguments.size()) {
        *error = flag + " needs a value";
        return false;
      }
      value = arguments[++i];
      return true;
    };
    if (flag == "--help" || flag == "-h") {
      options->help = true;
      continue;
    }
    if (flag == "--no-sandbox") {
      options->no_sandbox = true;
      continue;
    }
    bool matched = false;
    for (const auto& [name, field] : string_flags) {
      if (flag == name) {
        if (!take_value()) return false;
        options->*field = value;
        matched = true;
        break;
      }
    }
    if (matched) continue;
    for (const auto& f : int_flags) {
      if (flag == f.name) {
        if (!take_value()) return false;
        if (!ParseInt(value, f.min_v, f.max_v, &(options->*f.field))) {
          *error = f.err;
          return false;
        }
        matched = true;
        break;
      }
    }
    if (matched) continue;
    if (flag == "--headless-mode") {
      if (!take_value()) return false;
      if (value != "ozone" && value != "xvfb") {
        *error = "--headless-mode must be ozone or xvfb";
        return false;
      }
      options->headless_mode = value;
    } else if (flag == "--cdp-port") {
      if (!take_value()) return false;
      if (!ParseInt(value, 0, 65535, &options->cdp_port) ||
          (options->cdp_port != 0 && options->cdp_port < 1024)) {
        *error = "--cdp-port must be 0 or 1024-65535";
        return false;
      }
    } else {
      *error = "unknown argument '" + arguments[i] + "'";
      return false;
    }
  }
  if (options->help) return true;
  if (!protocol::IsValidProfileName(options->profile)) {
    *error = "invalid profile name '" + options->profile + "' (expected [a-z0-9][a-z0-9_-]{0,31})";
    return false;
  }
  if (options->profile_dir.empty()) {
    if (options->data_dir.empty()) {
      if (!environment_data_dir.empty()) options->data_dir = environment_data_dir + "/browser";
      else if (!home.empty()) options->data_dir = home + "/.omnigent/browser";
      else {
        *error = "cannot pick a data directory: pass --data-dir or --profile-dir";
        return false;
      }
    }
    options->profile_dir = options->data_dir + "/profiles/" + options->profile;
  }
  if (options->socket_path.empty()) options->socket_path = options->profile_dir + "/host.sock";
  return true;
}

}  // namespace rb
