#!/bin/sh
# Run on the Mac inside the host manager's private terminal.
set -eu
umask 077
dest=$1
target=$2
directory=$3
installer=$4
control="$directory/master"
ssh=${5:-/usr/bin/ssh}
cleanup() {
  "$ssh" -S "$control" -O exit -- "$dest" </dev/null >/dev/null 2>&1 || :
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
# OpenSSH owns its host-key and password prompts on this terminal.
"$ssh" -MNf -S "$control" -o ControlPersist=60 -o StrictHostKeyChecking=ask -o ServerAliveInterval=15 \
  -o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes -o RemoteCommand=none \
  -o ServerAliveCountMax=2 -o ConnectionAttempts=1 -o ConnectTimeout=25 -- "$dest"
run() {
  # A closed control connection must never start an independent login.
  "$ssh" -S "$control" -o BatchMode=yes -o ProxyCommand=false -o ClearAllForwardings=yes "$@"
}
remote_path='PATH="$HOME/.local/bin:$HOME/.cargo/bin:$PATH"; export PATH'
remote_command() { printf "sh -c '%s; %s'" "$remote_path" "$1"; }
remote() { run -T -- "$dest" "$(remote_command "$1")"; }
if ! remote 'command -v omnigent >/dev/null'; then
  if [ ! -r "$installer" ]; then
    echo 'Install the Omnigent CLI on this machine, then connect again.'
    exit 1
  fi
  printf 'Omnigent is missing on %s. Install the CLI and uv if needed? [y/N] ' "$dest"
  IFS= read -r answer
  case "$answer" in y|Y|yes|YES) ;; *) echo 'Installation canceled.'; exit 1;; esac
  remote 'if ! command -v uv >/dev/null; then curl -fsSL https://astral.sh/uv/install.sh | sh || exit 1; fi; sh -s -- --non-interactive' <"$installer"
fi
echo 'If sign-in is needed, click its link in this terminal and confirm the code.'
run -tt -- "$dest" "$(remote_command "BROWSER=none omnigent login \"$target\"")"
remote "omnigent host --server \"$target\" --background --non-interactive"
remote "OMNIGENT_WRAPPER_BYPASS=1 omnigent host status --server \"$target\" --json" > "$directory/status.json"
