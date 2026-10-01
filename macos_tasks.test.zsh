#!/bin/zsh -f
set -euo pipefail

fail() {
    print -u2 -- "$1"
    exit 1
}

cd "${0:A:h}"
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
cp mise.toml update-macos.swift "$root"
mkdir -p "$root/misc/osx"
cp -R misc/osx/Rio.app "$root/misc/osx/"
cd "$root"
export MISE_TRUSTED_CONFIG_PATHS="$root"
export RIO_INSTALL_PATH="$root/Test Apps/Rio.app"
export RELEASE="$root/build artifacts/rio"
export LOG="$root/calls"
unset RIO_RESTART_UNSET
export HERDR_ENV=1 HERDR_SOCKET_PATH=test
mkdir -p "$root/bin" "$root/.cargo/bin" "${RELEASE:h}"
cp /usr/bin/true "$RELEASE"

cat > "$root/bin/cargo" <<'SH'
#!/bin/sh
if [ "$FAIL" = shim ]; then exit 1; fi
if [ "$1" = --version ]; then exit 0; fi
exec "$TEST_CARGO" "$@"
SH
export TEST_CARGO="$root/.cargo/bin/cargo"
cat > "$TEST_CARGO" <<'SH'
#!/bin/sh
echo build >> "$LOG"
printf '{"reason":"compiler-artifact","target":{"name":"rio"},"package_id":"path+file:///tmp#rioterm@0.6.0","executable":"%s"}\n' "$RELEASE"
test "$FAIL" != build
SH
cat > "$root/bin/open" <<'SH'
#!/bin/sh
echo open >> "$LOG"
test "$1" = -n && test "$2" = "$RIO_INSTALL_PATH" || { echo 'Launch only the installed app' >&2; exit 1; }
test -z "$HERDR_ENV" || { echo 'Restart outside the old Herdr session' >&2; exit 1; }
test "$HERDR_SOCKET_PATH" = "$EXPECTED_SOCKET" || { echo 'Only remove the requested variables' >&2; exit 1; }
test "$FAIL" != open
SH
chmod +x "$root/bin/"* "$TEST_CARGO"
export PATH="$root/bin:$PATH"
[[ "$(mise x -- which open)" == "$root/bin/open" ]] || fail 'Use the simulated launcher'
export FAIL=''
app=$RIO_INSTALL_PATH
bin=Contents/MacOS/rio

HOME="$root" FAIL=shim EXPECTED_SOCKET=test mise run update
export RIO_RESTART_UNSET="HERDR_ENV HERDR_SOCKET_PATH"
[[ -x "$app/$bin" && ! -e "$app.bak" ]] || fail 'First update must install Rio'
[[ "$(cat "$LOG")" == $'build\nopen' ]] || fail 'Build and launch on first install'
codesign --verify --strict "$app"
[[ "$(plutil -extract CFBundleShortVersionString raw -o - "$app/Contents/Info.plist")" == 0.6.0 ]] ||
    fail 'Use the built release version'

cat >> update-macos.swift <<'SWIFT'

final class NSRunningApplication {
    let bundleURL: URL?
    var isTerminated = false
    init(_ path: String) { bundleURL = URL(fileURLWithPath: path, isDirectory: true) }

    static func runningApplications(withBundleIdentifier id: String) -> [NSRunningApplication] {
        precondition(id == "com.raphaelamorim.rio")
        let target = ProcessInfo.processInfo.environment["RIO_INSTALL_PATH"]!
        guard FileManager.default.fileExists(atPath: target) else { return [] }
        return [NSRunningApplication("/Applications/Nix Apps/Rio.app"), NSRunningApplication(target)]
    }

    func terminate() -> Bool {
        let env = ProcessInfo.processInfo.environment
        precondition(bundleURL?.path == env["RIO_INSTALL_PATH"])
        if env["FAIL"] == "close" { return false }
        isTerminated = true
        raise(SIGHUP)
        return true
    }
}
SWIFT

print old > "$app/$bin"
for step in build close; do
    : > "$LOG"
    if FAIL=$step mise run update; then fail "Report a failed $step"; fi
    [[ "$(cat "$LOG")" == build ]] || fail "Skip launch on failed $step"
    [[ "$(cat "$app/$bin")" == old && ! -e "$app.bak" ]] || fail "Preserve Rio on failed $step"
done

: > "$LOG"
if FAIL=open mise run update; then fail 'Report a failed launch'; fi
[[ "$(cat "$LOG")" == $'build\nopen' ]] ||
    fail 'Restart only after the build succeeds and the calling terminal closes'
[[ -f "$app.bak/$bin" && "$(cat "$app.bak/$bin")" == old ]] || fail 'Keep the previous app on failed launch'
codesign --verify --strict "$app"

mise run update
codesign --verify --strict "$app.bak" || fail 'Retain the latest signed backup'

mv "$app.bak" "$root/saved"
ln -s "$root/saved" "$app.bak"
if mise run update; then fail 'Refuse to overwrite a linked backup'; fi
[[ -L "$app.bak" ]] || fail 'Preserve the backup link'
codesign --verify --strict "$app.bak" || fail 'Preserve the linked app'

mkdir "$root/Other.app"
cp -R misc/osx/Rio.app "$root/Incomplete.app"
ln -s "$app" "$root/Linked.app"
for target in "$root/not-an-app" "$root/Other.app" "$root/Linked.app" "$root/Incomplete.app"; do
    if RIO_INSTALL_PATH="$target" mise run update; then fail "Refuse unsafe target $target"; fi
done
print 'PASS: Updating Rio on macOS keeps the previous app'
