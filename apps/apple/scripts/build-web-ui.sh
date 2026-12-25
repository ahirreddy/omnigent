#!/usr/bin/env bash
# Builds the standalone Omnigent web SPA from web/ into apps/apple/build/WebUI so native Apple
# apps can serve the SPA locally over the ClientCore loopback bridge for every workspace type
# (including Databricks workspaces whose API root /api/2.0/omnigent does not serve index.html).
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
apple_root="$(cd "$script_dir/.." && pwd)"
repo_root="$(cd "$apple_root/../.." && pwd)"
staging="$apple_root/build/WebUIBuild"
output="$apple_root/build/WebUI"

mkdir -p "$staging/web"
cp "$repo_root/pnpm-lock.yaml" "$staging/"
if [[ -d "$repo_root/patches" ]]; then
  rsync -a --delete "$repo_root/patches/" "$staging/patches/"
fi
cat >"$staging/package.json" <<'EOF'
{
  "name": "omnigent",
  "version": "0.0.0",
  "private": true
}
EOF

# Stage web/ source files without clobbering or depending on any root/web node_modules symlink.
rsync -a --delete \
  --exclude 'node_modules' \
  --exclude 'dist' \
  --exclude 'electron' \
  --exclude 'ios' \
  --exclude 'android' \
  --exclude '.storybook' \
  --exclude 'storybook-static' \
  "$repo_root/web/" "$staging/web/"
mkdir -p "$staging/web/electron/src"
rsync -a --delete "$repo_root/web/electron/src/" "$staging/web/electron/src/"

# Minimal workspace manifest containing only `web` so pnpm doesn't install electron/vscode/etc.
cat >"$staging/pnpm-workspace.yaml" <<'EOF'
packages:
  - 'web'
EOF
# Preserve catalog and overrides from the root pnpm-workspace.yaml (omit cooldown metadata for offline/mirror builds of the locked graph).
awk '/^packageExtensions:/,0' "$repo_root/pnpm-workspace.yaml" >>"$staging/pnpm-workspace.yaml"

pnpm_cmd=(npx --yes pnpm)
if command -v pnpm >/dev/null 2>&1; then
  pnpm_cmd=(pnpm)
fi

(
  cd "$staging"
  "${pnpm_cmd[@]}" --config.manage-package-manager-versions=false --config.minimum-release-age=0 --filter web install --frozen-lockfile --ignore-scripts
  "${pnpm_cmd[@]}" --config.manage-package-manager-versions=false --filter web run build
)

rm -rf "$output"
mkdir -p "$output"
cp -R "$staging/omnigent/server/static/web-ui/." "$output/"
echo "==> built standalone WebUI bundle at $output"
