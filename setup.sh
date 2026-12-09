#!/usr/bin/env bash
#
# Installs the Shortspan CLI on a GitHub Actions runner and, given a token,
# signs it in for the rest of the job.
#
# Read by action.yml with every input passed as an INPUT_* environment
# variable. Runs under bash on Linux, macOS and Windows (Git Bash) runners.
#
# What it never does: print, reveal or export a secret's value. Later steps
# inject secrets into one process at a time with `shortspan run` or
# `shortspan secret run`, which is the point of using a broker in CI.
set -euo pipefail

fail() {
    # One annotation per failure, carrying the cause and the fix, so the
    # workflow summary says what to change without opening the log.
    printf '::error title=Shortspan setup::%s\n' "$1" >&2
    exit 1
}

have() { command -v "$1" >/dev/null 2>&1; }

host="${INPUT_HOST:-https://shortspan.dev}"
host="${host%/}"
requested="${INPUT_VERSION:-latest}"
requested="${requested#v}"
token="${INPUT_TOKEN:-}"
organization="${INPUT_ORGANIZATION:-}"
project="${INPUT_PROJECT:-}"

case "$host" in
    https://*) ;;
    *) fail "host '$host' is not an https:// URL. Set the 'host' input to your deployment's address, for example https://shortspan.dev." ;;
esac

# Settle the inputs before downloading anything, so a mistake costs one
# second rather than a download.
if [ -n "$project" ] && [ -z "$organization" ]; then
    fail "'project: $project' was given without 'organization'. Project slugs are only unique inside an organization; add 'organization: <slug>' (list them with: shortspan org list)."
fi
if [ -n "$organization" ] && [ -z "$token" ]; then
    fail "'organization' was given but 'token' is empty. Add 'token: \${{ secrets.SHORTSPAN_TOKEN }}', creating the secret from: shortspan token create github-actions"
fi
case "$token" in
    *$'\n'*|*$'\r'*) fail "the token contains a line break, so it was pasted with extra text. Re-create the SHORTSPAN_TOKEN repository secret with the token alone." ;;
esac

# ── Platform ─────────────────────────────────────────────────────────────────
case "${RUNNER_OS:-$(uname -s)}" in
    Linux|linux)            os=linux ;;
    macOS|Darwin|darwin)    os=darwin ;;
    Windows|MINGW*|MSYS*)   os=windows ;;
    *) fail "unsupported runner OS '${RUNNER_OS:-$(uname -s)}'. Use an ubuntu-, macos- or windows- runner." ;;
esac

case "${RUNNER_ARCH:-$(uname -m)}" in
    X64|x86_64|amd64)       arch=amd64 ;;
    ARM64|arm64|aarch64)    arch=arm64 ;;
    *) fail "unsupported runner architecture '${RUNNER_ARCH:-$(uname -m)}'. Shortspan publishes amd64 and arm64 builds." ;;
esac

if [ "$os" = windows ] && [ "$arch" = arm64 ]; then
    fail "there is no windows/arm64 build. Use windows-latest (x64), or an ubuntu-24.04-arm runner."
fi

extension=tar.gz
binary=shortspan
if [ "$os" = windows ]; then
    extension=zip
    binary=shortspan.exe
fi

# ── Version ──────────────────────────────────────────────────────────────────
if [ "$requested" = latest ]; then
    manifest=$(curl -fsSL --retry 3 -H 'Accept: application/json' \
        "$host/api/v1/cli/releases/latest?platform=$os&architecture=$arch") \
        || fail "could not reach $host/api/v1/cli/releases/latest. Check the 'host' input, or pin 'version' to skip this lookup."
    version=$(printf '%s' "$manifest" | sed -n 's/.*"current_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
    [ -n "$version" ] || fail "$host has not published a CLI release yet. Pin 'version' to one that exists."
else
    if ! printf '%s' "$requested" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$'; then
        fail "version '$INPUT_VERSION' is not a release number. Use 'latest' or a version such as 1.3.2."
    fi
    version="$requested"
fi

archive="shortspan_${version}_${os}_${arch}.${extension}"
base="$host/downloads/cli/v${version}"

# ── Download and verify ──────────────────────────────────────────────────────
root="${RUNNER_TEMP:-$(mktemp -d)}"
if have cygpath; then
    root=$(cygpath -u "$root")
fi
work="$root/shortspan-download"
install_dir="$root/shortspan/bin"
config_dir="$root/shortspan/config"
rm -rf "$work"
mkdir -p "$work" "$install_dir" "$config_dir"

curl -fsSL --retry 3 -o "$work/checksums.txt" "$base/checksums.txt" \
    || fail "Shortspan $version was not found at $base. Check the version exists (see $host/api/v1/cli/releases/latest), or use 'latest'."

expected=$(awk -v name="$archive" '$2 == name { print $1 }' "$work/checksums.txt")
[ -n "$expected" ] || fail "Shortspan $version has no $os/$arch build in its checksums.txt. Pick a runner this release supports, or another version."

curl -fsSL --retry 3 -o "$work/$archive" "$base/$archive" \
    || fail "download failed: $base/$archive. Re-run the job; if it persists, the release is incomplete."

if have sha256sum; then
    actual=$(sha256sum "$work/$archive" | cut -d' ' -f1)
elif have shasum; then
    actual=$(shasum -a 256 "$work/$archive" | cut -d' ' -f1)
else
    fail "neither sha256sum nor shasum is on this runner, so the download cannot be verified. Install coreutils first."
fi

[ "$actual" = "$expected" ] \
    || fail "checksum mismatch for $archive: expected $expected, got $actual. Nothing was installed. Re-run the job; if it persists, report it to security@shortspan.dev."

if [ "$extension" = zip ]; then
    if have unzip; then
        unzip -q -o "$work/$archive" -d "$work/extracted"
    else
        pwsh -NoProfile -Command "Expand-Archive -Path '$(cygpath -w "$work/$archive")' -DestinationPath '$(cygpath -w "$work/extracted")' -Force"
    fi
else
    mkdir -p "$work/extracted"
    tar -xzf "$work/$archive" -C "$work/extracted"
fi

[ -f "$work/extracted/$binary" ] || fail "$archive did not contain $binary. The release is malformed; pin the previous version."
mv -f "$work/extracted/$binary" "$install_dir/$binary"
chmod +x "$install_dir/$binary"
rm -rf "$work"

# ── Expose it to the rest of the job ─────────────────────────────────────────
native() {
    if have cygpath; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

# A job-local config directory: a self-hosted runner must not carry one job's
# active project into the next, and nothing here should touch ~/.config.
export SHORTSPAN_CONFIG_DIR="$config_dir"
export SHORTSPAN_NO_UPDATE_CHECK=1
export SHORTSPAN_PLAIN=1

{
    printf 'SHORTSPAN_CONFIG_DIR=%s\n' "$(native "$config_dir")"
    printf 'SHORTSPAN_NO_UPDATE_CHECK=1\n'
    printf 'SHORTSPAN_PLAIN=1\n'
} >> "${GITHUB_ENV:-/dev/null}"

if [ "$host" != https://shortspan.dev ]; then
    export SHORTSPAN_API_HOST="$host"
    printf 'SHORTSPAN_API_HOST=%s\n' "$host" >> "${GITHUB_ENV:-/dev/null}"
fi

printf '%s\n' "$(native "$install_dir")" >> "${GITHUB_PATH:-/dev/null}"

{
    printf 'version=%s\n' "$version"
    printf 'path=%s\n' "$(native "$install_dir/$binary")"
} >> "${GITHUB_OUTPUT:-/dev/null}"

"$install_dir/$binary" version

# ── Sign in ──────────────────────────────────────────────────────────────────
if [ -n "$token" ]; then
    # Masked before it is written anywhere, so it cannot reach a log even if a
    # later step echoes its environment.
    printf '::add-mask::%s\n' "$token"
    export SHORTSPAN_TOKEN="$token"
    printf 'SHORTSPAN_TOKEN=%s\n' "$token" >> "${GITHUB_ENV:-/dev/null}"

    if [ -n "$organization" ]; then
        "$install_dir/$binary" org use "$organization" \
            || fail "could not select organization '$organization'. Check the slug with 'shortspan org list', and that the token's user is a member."
    fi

    if [ -n "$project" ]; then
        "$install_dir/$binary" project use "$project" \
            || fail "could not select project '$project' in '$organization'. Check the slug with 'shortspan project list', and that the token's user can see it."
    fi
fi

printf 'Shortspan CLI %s is ready at %s\n' "$version" "$(native "$install_dir/$binary")"
