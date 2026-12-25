// Child process and CPU accounting helpers (POSIX; Linux and macOS).
#pragma once

#include <sys/types.h>

#include <string>
#include <vector>

namespace rb {

struct ChildProcess {
  pid_t pid = -1;
  int stdin_fd = -1;
  int stdout_fd = -1;
  int stderr_fd = -1;
};

std::string FindExecutableOnPath(const std::string& name);
bool SpawnWithPipes(const std::vector<std::string>& argv, const std::vector<std::string>& env_extra,
                    ChildProcess* child, std::string* error);
bool RunCapture(const std::vector<std::string>& argv, std::string* output, int* exit_status,
                std::string* error);
bool ReapChild(pid_t pid, double* cpu_seconds, std::string* error);
bool ProcessCpuTime(pid_t pid, double* cpu_seconds, std::string* error);
bool ProcessTreeCpuTime(pid_t pid, double* cpu_seconds, std::string* error);
std::vector<pid_t> DescendantProcesses(pid_t root);
int SignalDescendants(pid_t root, int signal_number);
bool ProcessTreeResidentBytes(pid_t pid, long long* bytes, std::string* error);

}  // namespace rb
