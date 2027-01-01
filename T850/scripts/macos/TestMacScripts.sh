#!/usr/bin/env bash
# Syntax-check the macOS/iOS CI scripts, exercise the packaged T850.sh
# launcher against a fake read-only package, and test t850_select_xcode with a
# fake xcodebuild/xcrun (no build required).
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"

for script in "${SCRIPT_DIR}"/*.sh "${SOURCE_ROOT}/scripts/ios"/*.sh; do
  [[ -f "${script}" ]] || continue
  bash -n "${script}"
done
python3 "${SOURCE_ROOT}/scripts/validation/check_scene_catalog.py"

FIXTURE="$(mktemp -d "${TMPDIR:-/tmp}/t850-mac-scripts.XXXXXX")"
FIXTURE="$(cd -- "${FIXTURE}" && pwd)"
cleanup() {
  chmod -R u+w "${FIXTURE}" 2>/dev/null || true
  if [[ -n "${FIXTURE}" && "${FIXTURE}" == */t850-mac-scripts.* ]]; then
    rm -rf "${FIXTURE}"
  fi
}
trap cleanup EXIT

FAKE_BREW="${FIXTURE}/fake brew/bin"
FAKE_LOCAL="${FIXTURE}/fake usr local/bin"
mkdir -p "${FAKE_BREW}" "${FAKE_LOCAL}"
printf '#!/usr/bin/env bash\necho fake-brew-cmake\n' > "${FAKE_BREW}/cmake"
printf '#!/usr/bin/env bash\necho fake-local-ninja\n' > "${FAKE_LOCAL}/ninja"
chmod 755 "${FAKE_BREW}/cmake" "${FAKE_LOCAL}/ninja"

PKG="${FIXTURE}/T850-macOS-arm64-Release"
mkdir -p "${PKG}/Assets/Shaders" "${PKG}/Assets/Models" "${PKG}/Assets/Fonts" \
         "${PKG}/Assets/Textures" "${PKG}/Assets/Scenes" "${PKG}/Assets/Layouts"
printf '{"assets": []}\n' > "${PKG}/Assets/model-cloud-manifest.json"
printf '{}\n' > "${PKG}/config.json"
printf 'shader\n' > "${PKG}/Assets/Shaders/FS_Test.metal"
printf 'asset-version-1\n' > "${PKG}/.assets-version"
cp "${SCRIPT_DIR}/T850.sh" "${PKG}/T850.sh"
cp "${SCRIPT_DIR}/T850.command" "${PKG}/T850.command"
cat > "${PKG}/DownloadCloudAssets.py" <<'PY'
import os, pathlib, sys
root = pathlib.Path(sys.argv[sys.argv.index('--root') + 1])
(root / 'cloud-stub-ran').write_text('ok\n')
(root / 'cloud-stub-path.txt').write_text(os.environ.get('PATH', '') + '\n')
print('[T850] stub cloud assets')
PY
cat > "${PKG}/DayScene" <<'SH'
#!/usr/bin/env bash
printf 'DayScene\nPWD=%s\n' "$PWD"
printf 'ARG=%s\n' "$@"
SH
cat > "${PKG}/T8ditor" <<'SH'
#!/usr/bin/env bash
printf 'T8ditor\nPWD=%s\n' "$PWD"
printf 'ARG=%s\n' "$@"
SH
chmod 755 "${PKG}/T850.sh" "${PKG}/T850.command" "${PKG}/DownloadCloudAssets.py" "${PKG}/DayScene" "${PKG}/T8ditor"

DATA="${FIXTURE}/home/Library/Application Support/T850/DayScene"
chmod -R a-w "${PKG}"

out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --game-selftest --unattended)"
[[ "${out}" == DayScene$'\n'* ]] || { echo "unexpected launcher output: ${out}" >&2; exit 1; }
[[ "${out}" == *"PWD=${DATA}"* ]]
[[ "${out}" == *$'ARG=--config\nARG='"${DATA}"$'/config.json'* ]]
[[ "${out}" == *$'ARG=--game-selftest\nARG=--unattended'* ]]
[[ -f "${DATA}/Assets/model-cloud-manifest.json" ]]
[[ -f "${DATA}/Assets/Shaders/FS_Test.metal" ]]
[[ -f "${DATA}/config.json" ]]
[[ -f "${DATA}/cloud-stub-ran" ]]
[[ "$(cat "${DATA}/.package-assets-version")" == "asset-version-1" ]]

# --editor launches T8ditor from the same writable data directory.
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --editor --width 800)"
[[ "${out}" == T8ditor$'\n'* ]]
[[ "${out}" == *"PWD=${DATA}"* ]]
[[ "${out}" == *$'ARG=--api\nARG=metal'* ]]
[[ "${out}" == *$'ARG=--width\nARG=800'* ]]

# --no-download skips the downloader; --reset-config restores config.json.
rm -f "${DATA}/cloud-stub-ran"
printf 'user edit\n' > "${DATA}/config.json"
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --no-download --reset-config --scene 4 --sceneFile Scenes/HeightmapExample.t8scene)"
[[ ! -f "${DATA}/cloud-stub-ran" ]]
cmp -s "${PKG}/config.json" "${DATA}/config.json"
[[ "${out}" == *$'ARG=--scene\nARG=4'* ]]
[[ "${out}" == *$'ARG=--sceneFile\nARG=Scenes/HeightmapExample.t8scene'* ]]

# Explicit --data-dir wins; --help exits 0.
out="$(bash "${PKG}/T850.sh" --help)"
[[ "${out}" == *"--data-dir DIR"* ]]
[[ "${out}" == *"--download-only"* ]]
ALT="${FIXTURE}/alt-data"
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --no-download --data-dir "${ALT}")"
[[ "${out}" == *"PWD=${ALT}"* ]]
[[ -f "${ALT}/Assets/model-cloud-manifest.json" ]]

# --download-only stages and prints the downloader's progress, then exits without DayScene.
rm -f "${DATA}/cloud-stub-ran"
out="$(HOME="${FIXTURE}/home" bash "${PKG}/T850.sh" --download-only)"
[[ "${out}" == *"[T850] stub cloud assets"* ]] || { echo "download-only did not print downloader output: ${out}" >&2; exit 1; }
[[ "${out}" != DayScene* ]]
[[ -f "${DATA}/cloud-stub-ran" ]]

# Finder-like minimal PATH: appended Homebrew dirs reach the downloader, at the end.
rm -f "${DATA}/cloud-stub-path.txt"
out="$(env -i HOME="${FIXTURE}/home" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  T850_EXTRA_PATH_DIRS="${FAKE_BREW}:${FAKE_LOCAL}" \
  /bin/bash "${PKG}/T850.sh" --download-only)"
[[ "${out}" == *"[T850] stub cloud assets"* ]] || { echo "download-only env -i failed: ${out}" >&2; exit 1; }
[[ "$(cat "${DATA}/cloud-stub-path.txt")" == "/usr/bin:/bin:/usr/sbin:/sbin:${FAKE_BREW}:${FAKE_LOCAL}" ]] || {
  echo "FAIL T850.sh downloader PATH: $(cat "${DATA}/cloud-stub-path.txt")" >&2; exit 1; }

# ci_env.sh adds existing Homebrew dirs at the end of PATH (fake dirs, env -i).
CI_HOME="${FIXTURE}/ci-home"
mkdir -p "${CI_HOME}/.local/bin"
printf '#!/usr/bin/env bash\necho fake-local-cmake\n' > "${CI_HOME}/.local/bin/cmake"
chmod 755 "${CI_HOME}/.local/bin/cmake"
CI_OUT="$(env -i HOME="${CI_HOME}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" \
  T850_EXTRA_PATH_DIRS="${FAKE_BREW}:${FAKE_LOCAL}" \
  /bin/bash -c 'source "$1"; t850_require_tools cmake ninja; command -v cmake; command -v ninja; printf "PATH=%s\n" "$PATH"' \
  _ "${SCRIPT_DIR}/ci_env.sh")"
[[ "${CI_OUT}" == *"${CI_HOME}/.local/bin/cmake"* ]] || { echo "FAIL ci_env local/bin precedence: ${CI_OUT}" >&2; exit 1; }
[[ "${CI_OUT}" == *"${FAKE_LOCAL}/ninja"* ]] || { echo "FAIL ci_env appended tool lookup: ${CI_OUT}" >&2; exit 1; }
[[ "${CI_OUT}" == *"PATH=${CI_HOME}/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${FAKE_BREW}:${FAKE_LOCAL}"* ]] || {
  echo "FAIL ci_env PATH order: ${CI_OUT}" >&2; exit 1; }
grep -Fq 'T850_EXTRA_PATH_DIRS:-/opt/homebrew/bin:/usr/local/bin' "${SCRIPT_DIR}/ci_env.sh" || {
  echo "FAIL ci_env.sh default extra dirs changed" >&2; exit 1; }
grep -Fq 'T850_EXTRA_PATH_DIRS:-/opt/homebrew/bin:/usr/local/bin' "${SCRIPT_DIR}/T850.sh" || {
  echo "FAIL T850.sh default extra dirs changed" >&2; exit 1; }

# Real DownloadCloudAssets.py: SIGTERM exits normally and removes its temp.
python3 - "${SOURCE_ROOT}/steamdeck/DownloadCloudAssets.py" "${FIXTURE}/download-sigterm" <<'PY'
import hashlib, http.server, json, pathlib, signal, subprocess, sys, threading, time
downloader = pathlib.Path(sys.argv[1])
work = pathlib.Path(sys.argv[2])
root = work / "root"
payload = b"x" * (256 * 1024)
payload_sha = hashlib.sha256(payload).hexdigest()

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def do_GET(self):
        if self.path == "/manifest.json":
            port = self.server.server_address[1]
            body = json.dumps({"models": [{
                "localRelativePath": "Models/Slow.bin",
                "url": f"http://127.0.0.1:{port}/asset.bin",
                "size": len(payload),
                "sha256": payload_sha,
            }]}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif self.path == "/asset.bin":
            self.send_response(200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            try:
                for start in range(0, len(payload), 16 * 1024):
                    self.wfile.write(payload[start:start + 16 * 1024])
                    self.wfile.flush()
                    time.sleep(0.05)
            except (BrokenPipeError, ConnectionResetError):
                pass
        else:
            self.send_error(404)

class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True

server = Server(("127.0.0.1", 0), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
manifest = f"http://127.0.0.1:{server.server_address[1]}/manifest.json"
proc = subprocess.Popen(
    [sys.executable, str(downloader), "--root", str(root),
     "--model-manifest-url", manifest, "--texture-manifest-url", manifest,
     "--jobs", "1", "--fresh-seconds", "0", "--no-stamp"],
    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
try:
    deadline = time.time() + 10
    temps = []
    while time.time() < deadline:
        temps = list(root.glob("Assets/**/*.download"))
        if temps or proc.poll() is not None:
            break
        time.sleep(0.02)
    if not temps:
        if proc.poll() is None:
            proc.kill()
        out = proc.communicate(timeout=5)[0]
        print(f"FAIL DownloadCloudAssets.py did not create a .download temp: {out}")
        sys.exit(1)
    proc.send_signal(signal.SIGTERM)
    out = proc.communicate(timeout=10)[0]
    remaining = list(root.glob("Assets/**/*.download"))
    target = root / "Assets" / "Models" / "Slow.bin"
    if remaining or target.exists() or proc.returncode != 143 or "Downloading 1 asset(s)" not in out:
        print(f"FAIL DownloadCloudAssets.py SIGTERM: rc={proc.returncode} remaining={remaining} "
              f"target={target.exists()} out={out!r}")
        sys.exit(1)
    print("ok - DownloadCloudAssets.py SIGTERM exits 143 and removes its .download temp")
finally:
    server.shutdown()
    server.server_close()
PY

# --- t850_remove_dir safety tests (throwaway copy + fake rm) ---------------
REMOVE_ROOT="${FIXTURE}/Repo"
REMOVE_T850="${REMOVE_ROOT}/T850"
REMOVE_CI="${REMOVE_T850}/scripts/macos/ci_env.sh"
mkdir -p "${REMOVE_T850}/scripts/macos" "${REMOVE_T850}/Framework" "${REMOVE_T850}/Framework With Space" "${REMOVE_T850}/build/good" "${REMOVE_T850}/build/good folder" "${REMOVE_T850}/nested"
cp "${SCRIPT_DIR}/ci_env.sh" "${REMOVE_CI}"
printf 'tracked\n' > "${REMOVE_T850}/Framework/Tracked.cpp"
printf 'tracked\n' > "${REMOVE_T850}/Framework With Space/Tracked Space.txt"
git -C "${REMOVE_ROOT}" init -q
git -C "${REMOVE_ROOT}" add T850/Framework/Tracked.cpp "T850/Framework With Space/Tracked Space.txt" T850/scripts/macos/ci_env.sh
git -C "${REMOVE_ROOT}" -c user.name=T850 -c user.email=t850@example.invalid -c commit.gpgsign=false commit -q -m init
git -C "${REMOVE_T850}/nested" init -q
printf 'nested\n' > "${REMOVE_T850}/nested/Tracked.txt"
git -C "${REMOVE_T850}/nested" add Tracked.txt
REMOVE_WT="${FIXTURE}/remove-dir-worktree"
git -C "${REMOVE_ROOT}" worktree add -q --detach "${REMOVE_WT}" HEAD
REMOVE_LINK="${FIXTURE}/remove-dir-source-link"
ln -s "${REMOVE_T850}" "${REMOVE_LINK}"
REMOVE_TRACKED_LINK="${FIXTURE}/remove-dir-framework-link"
ln -s "${REMOVE_T850}/Framework" "${REMOVE_TRACKED_LINK}"
mkdir -p "${REMOVE_T850}/subfile" "${REMOVE_ROOT}/.git/modules"
git -C "${REMOVE_T850}/subfile" init -q --separate-git-dir="${REMOVE_ROOT}/.git/modules/subfile"
printf 'sub\n' > "${REMOVE_T850}/subfile/Tracked.txt"
git -C "${REMOVE_T850}/subfile" add Tracked.txt
REMOVE_HOME="${FIXTURE}/remove-dir-home"
mkdir -p "${REMOVE_HOME}"
FAKE_RM_BIN="${FIXTURE}/fake-rm-bin"
mkdir -p "${FAKE_RM_BIN}"
cat > "${FAKE_RM_BIN}/rm" <<'SH'
#!/bin/sh
printf 'FAKE-RM %s\n' "$*" >> "${FAKE_RM_LOG:?}"
exit 0
SH
chmod +x "${FAKE_RM_BIN}/rm"
FAKE_RM_LOG="${FIXTURE}/fake-rm.log"
remove_refusal_in() {
  local _name="$1" _path="$2" _ci="$3" _out="" _rc=0
  : > "${FAKE_RM_LOG}"
  _out="$(HOME="${REMOVE_HOME}" PATH="${FAKE_RM_BIN}:${PATH}" FAKE_RM_LOG="${FAKE_RM_LOG}" \
    bash -c 'set -euo pipefail; source "$1"; t850_remove_dir "$2"' _ "${_ci}" "${_path}" 2>&1)" || _rc=$?
  if [[ "${_rc}" -eq 0 || "${_out}" != *"t850_remove_dir: refusing"* || -s "${FAKE_RM_LOG}" ]]; then
    echo "FAIL t850_remove_dir refuse '${_name}' rc=${_rc} out=${_out} rm=$(cat "${FAKE_RM_LOG}")" >&2; exit 1
  fi
  printf 'ok - t850_remove_dir refuses %s\n' "${_name}"
}
remove_refusal() { remove_refusal_in "$1" "$2" "${REMOVE_CI}"; }
remove_refusal "empty" ""
remove_refusal "/" "/"
remove_refusal "." "."
remove_refusal ".." ".."
remove_refusal "source root" "${REMOVE_T850}"
remove_refusal "source root with slash" "${REMOVE_T850}/"
remove_refusal "source root link" "${REMOVE_LINK}"
remove_refusal "source root link with slash" "${REMOVE_LINK}/"
remove_refusal "path with .." "${REMOVE_T850}/../T850"
remove_refusal "repository root" "${REMOVE_ROOT}"
remove_refusal "parent of repository" "$(dirname -- "${REMOVE_ROOT}")"
remove_refusal "home" "${REMOVE_HOME}"
remove_refusal "T850/Framework" "${REMOVE_T850}/Framework"
remove_refusal "nested repo path" "${REMOVE_T850}/nested"
remove_refusal_in "worktree T850" "${REMOVE_WT}/T850" "${REMOVE_WT}/T850/scripts/macos/ci_env.sh"
remove_refusal_in "worktree tracked folder" "${REMOVE_WT}/T850/Framework" "${REMOVE_WT}/T850/scripts/macos/ci_env.sh"
remove_refusal "double slash in path" "${REMOVE_ROOT}//T850"
remove_refusal "dot component in path" "${REMOVE_ROOT}/./T850"
remove_refusal "trailing dot in path" "${REMOVE_T850}/."
remove_refusal "link to tracked folder" "${REMOVE_TRACKED_LINK}"
remove_refusal "tracked folder with space" "${REMOVE_T850}/Framework With Space"
remove_refusal "repository .git" "${REMOVE_ROOT}/.git"
remove_refusal ".git/objects" "${REMOVE_ROOT}/.git/objects"
remove_refusal "nested repo .git" "${REMOVE_T850}/nested/.git"
remove_refusal "submodule-like .git file" "${REMOVE_T850}/subfile/.git"
remove_refusal "worktree .git file" "${REMOVE_WT}/.git"
COMMON_GIT_DIR="$(git -C "${REMOVE_WT}" rev-parse --git-common-dir)"
case "${COMMON_GIT_DIR}" in /*) ;; *) COMMON_GIT_DIR="${REMOVE_WT}/${COMMON_GIT_DIR}" ;; esac
remove_refusal "linked worktree common git dir" "${COMMON_GIT_DIR}/objects"
if [[ -d "${FIXTURE}/repo/t850" ]]; then
  remove_refusal "source root other case" "${FIXTURE}/repo/t850"
  remove_refusal "repository root upper case" "${FIXTURE}/REPO"
  remove_refusal "tracked folder other case" "${FIXTURE}/repo/T850/framework"
else
  printf 'skip - filesystem is case-sensitive: upper/lower case path refusals\n'
fi
HOME_UPPER="$(printf '%s' "${REMOVE_HOME}" | tr '[:lower:]' '[:upper:]')"
if [[ -d "${HOME_UPPER}" ]]; then
  remove_refusal "home other case" "${HOME_UPPER}"
else
  printf 'skip - filesystem is case-sensitive: home case refusal\n'
fi
for _still in "${REMOVE_T850}" "${REMOVE_T850}/Framework" "${REMOVE_T850}/nested" \
    "${REMOVE_LINK}" "${REMOVE_TRACKED_LINK}" "${REMOVE_WT}/T850/Framework" "${REMOVE_HOME}"; do
  [[ -e "${_still}" ]] || { echo "FAIL t850_remove_dir removed ${_still} on refusal" >&2; exit 1; }
done
bash -c 'set -euo pipefail; source "$1"; t850_remove_dir "$2"' _ "${REMOVE_CI}" "${REMOVE_T850}/build/good" >/dev/null
[[ ! -e "${REMOVE_T850}/build/good" ]] || { echo "FAIL t850_remove_dir did not remove good folder" >&2; exit 1; }
bash -c 'set -euo pipefail; source "$1"; t850_remove_dir "$2"' _ "${REMOVE_CI}" "${REMOVE_T850}/build/good folder" >/dev/null
[[ ! -e "${REMOVE_T850}/build/good folder" ]] || { echo "FAIL t850_remove_dir did not remove good folder with space" >&2; exit 1; }
GOOD_MKTEMP="$(mktemp -d "${TMPDIR:-/tmp}/t850-remove-dir.XXXXXX")"
bash -c 'set -euo pipefail; source "$1"; t850_remove_dir "$2"' _ "${REMOVE_CI}" "${GOOD_MKTEMP}" >/dev/null
[[ ! -e "${GOOD_MKTEMP}" ]] || { echo "FAIL t850_remove_dir did not remove mktemp dir" >&2; exit 1; }
printf 'ok - t850_remove_dir removes good build and mktemp folders\n'
: > "${FAKE_RM_LOG}"
OPT_RC=0
OPT_OUT="$(HOME="${REMOVE_HOME}" PATH="${FAKE_RM_BIN}:${PATH}" FAKE_RM_LOG="${FAKE_RM_LOG}" \
  bash "${SCRIPT_DIR}/BuildMacRelease.sh" --build-dir "" --clean 2>&1)" || OPT_RC=$?
[[ "${OPT_RC}" -ne 0 && "${OPT_OUT}" == *"--build-dir must not be empty."* && ! -s "${FAKE_RM_LOG}" ]] || {
  echo "FAIL --build-dir empty option: rc=${OPT_RC} out=${OPT_OUT} rm=$(cat "${FAKE_RM_LOG}")" >&2; exit 1; }
printf 'ok - BuildMacRelease.sh rejects empty --build-dir before any rm\n'

# --- Fake xcodebuild / xcrun tests for t850_select_xcode -------------------
FAKE_XCODE_BIN="${FIXTURE}/fake-xcode-bin"
FAKE_XCODE_DEV="${FIXTURE}/FakeXcode.app/Contents/Developer"
EMPTY_APPS="${FIXTURE}/empty-applications"
mkdir -p "${FAKE_XCODE_BIN}" "${FAKE_XCODE_DEV}" "${EMPTY_APPS}"
cat > "${FAKE_XCODE_BIN}/xcodebuild" <<'SH'
#!/usr/bin/env bash
if [[ -n "${FAKE_XCODE_FAIL:-}" ]]; then
  printf 'xcodebuild: error: fake failure\n'
  exit 1
fi
printf 'Xcode %s\nBuild version FAKE\n' "${FAKE_XCODE_VERSION:?}"
SH
cat > "${FAKE_XCODE_BIN}/xcrun" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "${FAKE_XCODE_VERSION:-27.3}"
SH
chmod 755 "${FAKE_XCODE_BIN}/xcodebuild" "${FAKE_XCODE_BIN}/xcrun"

XCODE_CASE_LOG="${FIXTURE}/xcode-case.log"
# $1 name, $2 expected exit class (0 or nonzero), $3 fake Xcode version; rest
# are NAME=VALUE environment assignments (GITHUB_ACTIONS, T850_XCODE_...).
run_xcode_case() {
  local _name="$1" _expect="$2" _version="$3"; shift 3
  local _rc=0
  env -i PATH="${FAKE_XCODE_BIN}:/usr/bin:/bin:/usr/sbin:/sbin" \
    HOME="${FIXTURE}/home" FAKE_XCODE_VERSION="${_version}" "$@" \
    /bin/bash -c 'source "$1"; t850_select_xcode' _ "${SCRIPT_DIR}/ci_env.sh" \
    > "${XCODE_CASE_LOG}" 2>&1 || _rc=$?
  if [[ "${_expect}" == "0" && "${_rc}" -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s:\n' "${_name}" "${_rc}"; cat "${XCODE_CASE_LOG}" >&2; exit 1
  fi
  if [[ "${_expect}" == "nonzero" && "${_rc}" -eq 0 ]]; then
    printf 'FAIL %s: expected nonzero exit:\n' "${_name}"; cat "${XCODE_CASE_LOG}" >&2; exit 1
  fi
  printf 'ok - %s (exit %s)\n' "${_name}" "${_rc}"
}
xcode_assert_has() {
  grep -Fq -- "$1" "${XCODE_CASE_LOG}" || { printf 'FAIL %s: %s missing from:\n' "$2" "$1"; cat "${XCODE_CASE_LOG}" >&2; exit 1; }
}
xcode_assert_lacks() {
  if grep -Fq -- "$1" "${XCODE_CASE_LOG}"; then
    printf 'FAIL %s: unexpected %s in:\n' "$2" "$1"; cat "${XCODE_CASE_LOG}" >&2; exit 1
  fi
}
xcode_assert_one_warning() {
  local _count
  _count="$(grep -c '^\[T850 ci\] WARNING:' "${XCODE_CASE_LOG}" || true)"
  [[ "${_count}" -eq 1 ]] || { printf 'FAIL %s: expected 1 warning, got %s:\n' "$1" "${_count}"; cat "${XCODE_CASE_LOG}" >&2; exit 1; }
}

run_xcode_case "Xcode 27.2 older locally fails" nonzero 27.2 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.3 or newer is required (found 27.2 at ${FAKE_XCODE_DEV})" "older local"
xcode_assert_lacks "WARNING:" "older local"

run_xcode_case "Xcode 27.3 locally passes without warning" 0 27.3 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "[T850 ci] DEVELOPER_DIR=${FAKE_XCODE_DEV} (Xcode 27.3; macOS SDK 27.3, iOS SDK 27.3, Simulator SDK 27.3)" "equal local"
xcode_assert_lacks "WARNING:" "equal local"

run_xcode_case "Xcode 27.4 locally passes with one warning" 0 27.4 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.4 is newer than the verified 27.3; continuing locally (CI pins 27.3)." "newer local"
xcode_assert_has "[T850 ci] DEVELOPER_DIR=${FAKE_XCODE_DEV} (Xcode 27.4; macOS SDK 27.4, iOS SDK 27.4, Simulator SDK 27.4)" "newer local"
xcode_assert_one_warning "newer local"

run_xcode_case "Xcode 27.10 locally is newer than 27.3" 0 27.10 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.10 is newer than the verified 27.3; continuing locally (CI pins 27.3)." "newer 27.10"
xcode_assert_one_warning "newer 27.10"

run_xcode_case "Xcode 27.3.1 locally is newer than 27.3" 0 27.3.1 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.3.1 is newer than the verified 27.3; continuing locally (CI pins 27.3)." "newer 27.3.1"

run_xcode_case "Xcode 27.3 with GITHUB_ACTIONS passes" 0 27.3 GITHUB_ACTIONS=true T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "[T850 ci] DEVELOPER_DIR=${FAKE_XCODE_DEV} (Xcode 27.3;" "equal CI"
xcode_assert_lacks "WARNING:" "equal CI"

run_xcode_case "Xcode 27.4 with GITHUB_ACTIONS fails" nonzero 27.4 GITHUB_ACTIONS=true T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "Xcode 27.3 is required (found 27.4 at ${FAKE_XCODE_DEV})" "newer CI"
xcode_assert_lacks "WARNING:" "newer CI"

run_xcode_case "no Xcode installed fails clearly" nonzero 27.3 T850_XCODE_APP_DIR="${EMPTY_APPS}"
xcode_assert_has "Xcode 27.3 was not found at ${EMPTY_APPS}/Xcode_27.3.app or ${EMPTY_APPS}/Xcode.app." "no Xcode"
xcode_assert_has "Set T850_XCODE_DEVELOPER_DIR to its Contents/Developer directory." "no Xcode"

run_xcode_case "non-numeric xcodebuild version fails clearly" nonzero not-a-version T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "did not report a numeric Xcode version (first line: 'Xcode not-a-version')" "malformed version"
xcode_assert_has "Expected Xcode 27.3 or newer." "malformed version"

run_xcode_case "xcodebuild failure is reported" nonzero 27.3 FAKE_XCODE_FAIL=1 T850_XCODE_DEVELOPER_DIR="${FAKE_XCODE_DEV}"
xcode_assert_has "xcodebuild failed with DEVELOPER_DIR=${FAKE_XCODE_DEV}: xcodebuild: error: fake failure" "xcodebuild failure"

# --- Native launcher: BuildMacLauncher.sh, --selftest and --print-command ----
BUILT_APP="${FIXTURE}/built/T850Launcher.app"
if ! bash "${SCRIPT_DIR}/BuildMacLauncher.sh" --output "${BUILT_APP}" >"${FIXTURE}/build-launcher.log" 2>&1; then
  cat "${FIXTURE}/build-launcher.log" >&2
  echo "FAIL BuildMacLauncher.sh failed" >&2
  exit 1
fi
for built in Contents/MacOS/T850Launcher Contents/Info.plist Contents/Resources/scenes.json Contents/Resources/AppIcon.icns; do
  [[ -e "${BUILT_APP}/${built}" ]] || { echo "FAIL launcher bundle missing ${built}" >&2; exit 1; }
done
plutil -lint "${BUILT_APP}/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "${BUILT_APP}" || { echo "FAIL launcher codesign verification" >&2; exit 1; }
LAUNCHER_INFO="$(vtool -show-build "${BUILT_APP}/Contents/MacOS/T850Launcher")"
[[ "$(printf '%s\n' "${LAUNCHER_INFO}" | awk '/platform /{print $2}' | sort -u | tr '\n' ' ')" == "MACOS " ]]
[[ "$(printf '%s\n' "${LAUNCHER_INFO}" | awk '/minos /{print $2}' | sort -u | tr '\n' ' ')" == "14.0 " ]]
if strings -a "${BUILT_APP}/Contents/MacOS/T850Launcher" | grep -E '/Users/|/opt/homebrew|/private/var/folders/|Librerias/vcpkg|T850/build/' \
  | grep -vE '^(/opt/homebrew/bin|/usr/local/bin)(:(/opt/homebrew/bin|/usr/local/bin))*$' >"${FIXTURE}/launcher-forbidden.txt"; then
  cat "${FIXTURE}/launcher-forbidden.txt" >&2
  echo "FAIL launcher binary contains absolute build/home paths" >&2
  exit 1
fi
# BuildMacLauncher --output refuses /, empty, and the source root before rm -rf Contents.
for bad_out in "/" "${SOURCE_ROOT}" "${SOURCE_ROOT}/" ""; do
  REFUSE_LOG="${FIXTURE}/refuse-$(printf '%s' "${bad_out}" | tr '/' '_').log"
  if bash "${SCRIPT_DIR}/BuildMacLauncher.sh" --output "${bad_out}" >"${REFUSE_LOG}" 2>&1; then
    echo "FAIL BuildMacLauncher.sh accepted --output '${bad_out}'" >&2
    exit 1
  fi
  if [[ "${bad_out}" == "" ]]; then
    grep -Fq -- "--output must not be empty." "${REFUSE_LOG}" || { cat "${REFUSE_LOG}" >&2; echo "FAIL empty --output message" >&2; exit 1; }
  else
    grep -Fq "refusing to replace" "${REFUSE_LOG}" || { cat "${REFUSE_LOG}" >&2; echo "FAIL --output '${bad_out}' refusal message" >&2; exit 1; }
  fi
done
[[ -f "${SOURCE_ROOT}/T850.sln" ]] || { echo "FAIL BuildMacLauncher.sh --output source root damaged the source tree" >&2; exit 1; }

# Existing output bundle: accepted only when its bundle id is the launcher's.
MATCH_APP="${FIXTURE}/existing-match/T850Launcher.app"
mkdir -p "$(dirname -- "${MATCH_APP}")"
cp -R "${BUILT_APP}" "${MATCH_APP}"
rm -f "${MATCH_APP}/Contents/Resources/AppIcon.icns"
if ! bash "${SCRIPT_DIR}/BuildMacLauncher.sh" --output "${MATCH_APP}" >"${FIXTURE}/match-rebuild.log" 2>&1; then
  cat "${FIXTURE}/match-rebuild.log" >&2
  echo "FAIL BuildMacLauncher.sh refused a matching existing bundle" >&2
  exit 1
fi
[[ -f "${MATCH_APP}/Contents/Resources/AppIcon.icns" ]] || { echo "FAIL BuildMacLauncher.sh did not replace matching bundle Contents/" >&2; exit 1; }
OTHER_APP="${FIXTURE}/other-app/Other.app"
mkdir -p "$(dirname -- "${OTHER_APP}")"
cp -R "${BUILT_APP}" "${OTHER_APP}"
plutil -replace CFBundleIdentifier -string com.example.other "${OTHER_APP}/Contents/Info.plist"
printf 'do-not-delete\n' > "${OTHER_APP}/Contents/marker.txt"
OTHER_RC=0
OTHER_OUT="$(bash "${SCRIPT_DIR}/BuildMacLauncher.sh" --output "${OTHER_APP}" 2>&1)" || OTHER_RC=$?
[[ "${OTHER_RC}" -ne 0 && "${OTHER_OUT}" == *"bundle id 'com.example.other' is not 'com.t850.launcher'"* ]] || {
  echo "FAIL BuildMacLauncher.sh other-app refusal: rc=${OTHER_RC} out=${OTHER_OUT}" >&2; exit 1; }
[[ -f "${OTHER_APP}/Contents/marker.txt" ]] || { echo "FAIL BuildMacLauncher.sh damaged another app bundle" >&2; exit 1; }
[[ "$(plutil -extract CFBundleIdentifier raw -o - "${OTHER_APP}/Contents/Info.plist")" == "com.example.other" ]] || {
  echo "FAIL BuildMacLauncher.sh modified another app Info.plist" >&2; exit 1; }
printf 'ok - BuildMacLauncher.sh accepts its own existing bundle and refuses another app\n'

# Package fixture with spaces in the path, read-only, with T850.sh next to the app.
SPACED="${FIXTURE}/T850 Package With Spaces/T850-macOS-arm64-Release"
mkdir -p "$(dirname -- "${SPACED}")"
cp -R "${PKG}" "${SPACED}"
chmod -R u+w "${SPACED}"
mkdir -p "${SPACED}/Assets/Scenes/Q3"
printf '{}\n' > "${SPACED}/Assets/Scenes/Q3/q3dm6_mod_3.t8scene"
printf '{}\n' > "${SPACED}/Assets/Scenes/Q3/q3dm6_mod_3_jolt.t8scene"
printf 'clip\n' > "${SPACED}/Assets/Scenes/Q3/q3dm6.t8q3clip"
printf '{}\n' > "${SPACED}/Assets/Scenes/HeightmapExample.t8scene"
cp -R "${BUILT_APP}" "${SPACED}/T850Launcher.app"
printf '{"sentinel":"do-not-touch"}\n' > "${SPACED}/config.json"
chmod -R a-w "${SPACED}"
LAUNCHER="${SPACED}/T850Launcher.app/Contents/MacOS/T850Launcher"
LHOME="${FIXTURE}/launcher-home"
LSUITE="com.t850.launcher.test.$$"
PKG_FILES_BEFORE="$(cd "${SPACED}" && find . -print | LC_ALL=C sort)"
CONFIG_BEFORE="$(cat "${SPACED}/config.json")"

out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --selftest)" || {
  echo "FAIL launcher --selftest (package mode) failed: ${out}" >&2; exit 1; }
[[ "${out}" == *"PASS launcher selftest"* ]] || { echo "FAIL launcher selftest output: ${out}" >&2; exit 1; }

out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command)"
[[ "${out}" == "'${SPACED}/T850.sh' --api metal "* ]] || { echo "FAIL package print-command: ${out}" >&2; exit 1; }
[[ "${out}" == *" --scene 7 "* && "${out}" == *" --width 1280 --height 720 "* && "${out}" == *" --logLevel info"* ]]
[[ "${out}" != *"--shaderFlow spirv"* ]]

out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command --scene 4)"
[[ "${out}" == *$'--scene 4'* && "${out}" == *"--sceneFile Scenes/Q3/q3dm6_mod_3_jolt.t8scene"* ]] || { echo "FAIL scene 4 default: ${out}" >&2; exit 1; }
BAD_RC=0
BAD_OUT="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command --scene 99 2>&1)" || BAD_RC=$?
[[ "${BAD_RC}" -ne 0 && "${BAD_OUT}" == *"scene 99 is not in the catalog"* ]] || {
  echo "FAIL --scene 99 should be rejected: rc=${BAD_RC} out=${BAD_OUT}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command --scene 4 --sceneFile Scenes/HeightmapExample.t8scene)"
[[ "${out}" == *"--sceneFile Scenes/HeightmapExample.t8scene"* ]] || { echo "FAIL scene 4 HeightmapExample: ${out}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command --api vulkan)"
[[ "${out}" == *"--api vulkan"* && "${out}" != *"--shaderFlow"* ]] || { echo "FAIL Vulkan print-command: ${out}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command --editor)"
[[ "${out}" == *" --editor --api metal"* && "${out}" != *"--scene"* ]] || { echo "FAIL editor print-command: ${out}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.pkg" "${LAUNCHER}" --print-command --scene 1 --benchmark --benchmarkMatrix --culling lazy --postProcessMode raster --fullscreen --width 1920 --height 1080 --logLevel debug --logFile --telemetry --dump-seconds 5 --keepRunning)"
for token in "--benchmarkMatrix" "--benchmarkSeconds 90" "benchmark_reports/dayscene_matrix_" "--culling lazy" "--postProcessMode raster" "--fullscreen" "--width 1920 --height 1080" "--logLevel debug" "--logFile logs/T850_" "--telemetry" "--telemetryFrequencyFrames 60" "--telemetryOutput logs/perf_telemetry.json" "--dumpSnapshot-seconds 5" "--keepRunning"; do
  [[ "${out}" == *"${token}"* ]] || { echo "FAIL package print-command missing '${token}': ${out}" >&2; exit 1; }
done
[[ "${PKG_FILES_BEFORE}" == "$(cd "${SPACED}" && find . -print | LC_ALL=C sort)" ]] || { echo "FAIL launcher wrote into the read-only package" >&2; exit 1; }
[[ "${CONFIG_BEFORE}" == "$(cat "${SPACED}/config.json")" ]] || { echo "FAIL launcher modified package config.json" >&2; exit 1; }

# Translocation/unknown location: no T850.sh next to the app -> plain Gatekeeper help.
TRANS="${FIXTURE}/Translocated/T850Launcher.app"
mkdir -p "$(dirname -- "${TRANS}")"
cp -R "${BUILT_APP}" "${TRANS}"
chmod -R a-w "${TRANS}"
TRANS_BIN="${TRANS}/Contents/MacOS/T850Launcher"
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.trans" "${TRANS_BIN}" --selftest)" || {
  echo "FAIL launcher --selftest (translocation fixture) failed: ${out}" >&2; exit 1; }
TRANS_RC=0
TRANS_OUT="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.trans" "${TRANS_BIN}" --print-command 2>&1)" || TRANS_RC=$?
[[ "${TRANS_RC}" -ne 0 ]] || { echo "FAIL translocated launcher print-command should fail without T850.sh" >&2; exit 1; }
for text in "Open Anyway" "xattr -dr com.apple.quarantine T850-macOS-arm64-Release" "T850.sh" "Do not disable Gatekeeper."; do
  [[ "${TRANS_OUT}" == *"${text}"* ]] || { echo "FAIL translocation message missing '${text}': ${TRANS_OUT}" >&2; exit 1; }
done

# Source-tree fixture with spaces in the path, read-only.
SRC="${FIXTURE}/T850 Source Tree/T850"
mkdir -p "${SRC}/scripts/macos" "${SRC}/scripts/ios" "${SRC}/Assets/Scenes" "${SRC}/steamdeck" "${SRC}/bin/macOS/Launcher"
: > "${SRC}/T850.sln"
cp "${SOURCE_ROOT}/scripts/scenes.json" "${SRC}/scripts/scenes.json"
cp "${SCRIPT_DIR}/BuildMacRelease.sh" "${SRC}/scripts/macos/BuildMacRelease.sh"
cp "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" "${SRC}/scripts/ios/BuildIOS.sh"
cp "${SOURCE_ROOT}/scripts/ios/RunIOSSimulator.sh" "${SRC}/scripts/ios/RunIOSSimulator.sh"
cp "${SOURCE_ROOT}/steamdeck/DownloadCloudAssets.py" "${SRC}/steamdeck/DownloadCloudAssets.py"
cp -R "${BUILT_APP}" "${SRC}/bin/macOS/Launcher/T850Launcher.app"
chmod -R a-w "${SRC}"
SRC_BIN="${SRC}/bin/macOS/Launcher/T850Launcher.app/Contents/MacOS/T850Launcher"
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --selftest)" || {
  echo "FAIL launcher --selftest (source mode) failed: ${out}" >&2; exit 1; }
[[ "${out}" == *"PASS launcher selftest"* ]]
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command)"
[[ "${out}" == "cd '${SRC}/bin/macOS/Release' && '${SRC}/bin/macOS/Release/DayScene' --api metal "* ]] || { echo "FAIL source print-command: ${out}" >&2; exit 1; }
[[ "${out}" == *" --scene 7 "* && "${out}" == *" --width 1280 --height 720 "* ]]
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --configuration Debug)"
[[ "${out}" == "cd '${SRC}/bin/macOS/Debug' && '${SRC}/bin/macOS/Debug/DayScene' "* ]] || { echo "FAIL Debug source print-command: ${out}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --editor)"
[[ "${out}" == "cd '${SRC}/bin/macOS/Release' && '${SRC}/bin/macOS/Release/T8ditor' --api metal "* ]] || { echo "FAIL source editor print-command: ${out}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --platform simulator --configuration Debug)"
[[ "${out}" == "'${SRC}/scripts/ios/RunIOSSimulator.sh' --app '${SRC}/bin/iOS-Simulator/Debug/DayScene.app' -- --api metal "* ]] || { echo "FAIL simulator print-command: ${out}" >&2; exit 1; }
[[ "${out}" == *" --scene 7 "* && "${out}" != *"--width"* && "${out}" != *"--height"* && "${out}" != *"--fullscreen"* ]]
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --platform simulator --api vulkan --fullscreen --shaderFlow spirv)"
[[ "${out}" == *" --api metal "* && "${out}" == *" --shaderFlow auto "* && "${out}" != *"--fullscreen"* ]] || { echo "FAIL simulator clamps: ${out}" >&2; exit 1; }
SIM_RC=0
SIM_OUT="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --platform simulator --editor 2>&1)" || SIM_RC=$?
[[ "${SIM_RC}" -ne 0 && "${SIM_OUT}" == *"T8ditor is not built for iPhone Simulator."* ]] || { echo "FAIL simulator editor: ${SIM_OUT}" >&2; exit 1; }
out="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --scene 4)"
[[ "${out}" == *"--sceneFile Scenes/Q3/q3dm6_mod_3_jolt.t8scene"* ]] || { echo "FAIL source scene 4 default: ${out}" >&2; exit 1; }
BAD_RC=0
BAD_OUT="$(HOME="${LHOME}" T850_LAUNCHER_PREFS_SUITE="${LSUITE}.src" "${SRC_BIN}" --print-command --scene 99 2>&1)" || BAD_RC=$?
[[ "${BAD_RC}" -ne 0 && "${BAD_OUT}" == *"scene 99 is not in the catalog"* ]] || {
  echo "FAIL source --scene 99 should be rejected: rc=${BAD_RC} out=${BAD_OUT}" >&2; exit 1; }

echo "PASS macOS/iOS script syntax, T850.sh launcher fixture, Xcode version selection, scene catalog and T850Launcher selftest/print-command"
