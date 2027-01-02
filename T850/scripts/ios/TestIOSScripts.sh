#!/usr/bin/env bash
# Syntax-check the iOS CI scripts (build, package, smoke) and the macOS helpers
# they source.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"

for script in "${SCRIPT_DIR}"/*.sh "${SOURCE_ROOT}/scripts/macos"/*.sh; do
  [[ -f "${script}" ]] || continue
  bash -n "${script}"
done
bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --help >/dev/null
bash "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" --help >/dev/null
BUILD_IOS_HELP="$(bash "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" --help)"
grep -Fq -- "--simulator-only" <<< "${BUILD_IOS_HELP}" || {
  echo "FAIL BuildIOS.sh --help does not document --simulator-only" >&2; exit 1; }
grep -Fq -- "with --simulator-only only the Simulator one" <<< "${BUILD_IOS_HELP}" || {
  echo "FAIL BuildIOS.sh --help does not describe --clean with --simulator-only" >&2; exit 1; }

# build.yml passes --app relative to the repository root.
REPO_ROOT="$(cd -- "${SOURCE_ROOT}/.." && pwd)"
SMOKE_OUT="$(cd / && bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --app T850/bin/missing/DayScene.app 2>&1 || true)"
if ! grep -Fq "Simulator app not found: ${REPO_ROOT}/T850/bin/missing/DayScene.app" <<< "${SMOKE_OUT}"; then
  printf '%s\n' "${SMOKE_OUT}" >&2
  echo "FAIL SmokeTestIOS.sh does not resolve a relative --app from the repository root" >&2
  exit 1
fi

# A hanging simctl must not hold a CI job, so every call that acts on a device goes through a limit.
UNBOUNDED="$(grep -nE 'xcrun simctl' "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" | \
  grep -vE 't850_run_bounded|simctl list|^[0-9]+: *(#|t850_die)' || true)"
if [[ -n "${UNBOUNDED}" ]]; then
  printf '%s\n' "${UNBOUNDED}" >&2
  echo "FAIL SmokeTestIOS.sh has simctl calls without a time limit" >&2
  exit 1
fi
# --device must be documented in the help text.
SMOKE_HELP="$(bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" --help)"
grep -Fq -- "--device NAME_OR_UDID" <<< "${SMOKE_HELP}" || {
  echo "FAIL SmokeTestIOS.sh --help does not document --device" >&2
  exit 1
}

# --- Zip-entry check: no pipefail/SIGPIPE race, exact files, folder prefixes --
# BuildIOS.sh used to feed `unzip -Z1` through `printf ... | grep -Fq` under
# set -euo pipefail. grep -q can stop before printf finishes writing a large
# listing, printf then gets SIGPIPE (141) and the pipeline reports a present
# entry as missing. Test the zip_entry_present helper extracted from
# BuildIOS.sh itself (no Xcode build needed), plus reproduce the old pipeline
# on a 3000-entry list with the match first.
if grep -Fq '"${entries}" | grep' "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh"; then
  echo "FAIL BuildIOS.sh still uses the printf | grep zip-entry pipeline" >&2
  exit 1
fi
BUILD_IOS_ZIP_FN="$(awk '/^zip_entry_present\(\) \{/ {in_fn=1} /^}/ && in_fn {print; exit} in_fn {print}' \
  "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh")"
[[ -n "${BUILD_IOS_ZIP_FN}" ]] || { echo "FAIL BuildIOS.sh does not define zip_entry_present" >&2; exit 1; }
eval "${BUILD_IOS_ZIP_FN}"
# Match first, then filler past the pipe buffer so an early grep -q leaves
# printf still writing.
ZIP_TEST_ENTRIES=$'DayScene.app/DayScene\nDayScene.app/Scenes/foo\nDayScene.app/Info.plist'
for _zip_i in $(seq 1 3000); do ZIP_TEST_ENTRIES+=$'\n'"DayScene.app/filler-${_zip_i}"; done
_old_zip_failures=0
for _zip_try in $(seq 1 200); do
  if ! printf '%s\n' "${ZIP_TEST_ENTRIES}" | grep -Fq 'DayScene.app/Scenes/'; then
    _old_zip_failures=$((_old_zip_failures + 1))
  fi
done
[[ "${_old_zip_failures}" -gt 0 ]] || {
  echo "FAIL old zip-entry pipeline did not show the pipefail/SIGPIPE race in 200 tries" >&2
  exit 1
}
zip_entry_present 'DayScene.app/DayScene' "${ZIP_TEST_ENTRIES}" || {
  echo "FAIL zip_entry_present missed DayScene.app/DayScene" >&2; exit 1; }
zip_entry_present 'DayScene.app/Scenes/' "${ZIP_TEST_ENTRIES}" || {
  echo "FAIL zip_entry_present missed the DayScene.app/Scenes/ prefix" >&2; exit 1; }
zip_entry_present 'DayScene.app/Info.plist' "${ZIP_TEST_ENTRIES}" || {
  echo "FAIL zip_entry_present missed DayScene.app/Info.plist" >&2; exit 1; }
_ONLY_SIBLING=$'DayScene.app/DayScene.something\nDayScene.app/Scenes.something/foo'
if zip_entry_present 'DayScene.app/DayScene' "${_ONLY_SIBLING}"; then
  echo "FAIL zip_entry_present matched DayScene.app/DayScene.something for DayScene.app/DayScene" >&2; exit 1
fi
if zip_entry_present 'DayScene.app/Scenes/' "${_ONLY_SIBLING}"; then
  echo "FAIL zip_entry_present matched DayScene.app/Scenes.something/ for DayScene.app/Scenes/" >&2; exit 1
fi
if zip_entry_present 'DayScene.app/Missing/' "${ZIP_TEST_ENTRIES}"; then
  echo "FAIL zip_entry_present matched a missing folder" >&2; exit 1
fi
_new_zip_failures=0
for _zip_try in $(seq 1 200); do
  zip_entry_present 'DayScene.app/Scenes/' "${ZIP_TEST_ENTRIES}" || _new_zip_failures=$((_new_zip_failures + 1))
  zip_entry_present 'DayScene.app/DayScene' "${ZIP_TEST_ENTRIES}" || _new_zip_failures=$((_new_zip_failures + 1))
done
[[ "${_new_zip_failures}" -eq 0 ]] || {
  echo "FAIL zip_entry_present failed ${_new_zip_failures} of 400 tries" >&2; exit 1; }
printf 'ok - zip_entry_present: old pipeline missed %s/200, new helper exact/prefix passed 400/400\n' "${_old_zip_failures}"
unset _zip_i _zip_try _old_zip_failures _new_zip_failures _ONLY_SIBLING ZIP_TEST_ENTRIES BUILD_IOS_ZIP_FN

# --- Fake-xcrun device selection tests -------------------------------------
# The fake xcrun answers `simctl list devices available` from a per-case
# fixture and records every call, so these cases never touch a real
# Simulator. It delegates non-simctl calls (SDK versions) to the real xcrun.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/t850-ios-scripts.XXXXXX")"
cleanup_ios() {
  if [[ -n "${WORK}" && "${WORK}" == */t850-ios-scripts.* ]]; then
    rm -rf "${WORK}"
  fi
}
trap cleanup_ios EXIT
FAKE_BIN="${WORK}/bin"
FAKE_APP="${WORK}/DayScene.app"
FAKE_DEVICES_FILE="${WORK}/devices.txt"
FAKE_XCRUN_LOG="${WORK}/xcrun.log"
mkdir -p "${FAKE_BIN}" "${FAKE_APP}"
printf '#!/bin/sh\nexit 0\n' > "${FAKE_APP}/DayScene"
chmod +x "${FAKE_APP}/DayScene"
export FAKE_XCRUN_LOG FAKE_DEVICES_FILE
export FAKE_REAL_XCRUN="$(command -v xcrun)"
cat > "${FAKE_BIN}/xcrun" <<'FAKE_XCRUN'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_XCRUN_LOG:?}"
if [[ "${1:-}" == "simctl" ]]; then
  case "${2:-}" in
    list) cat "${FAKE_DEVICES_FILE:?}"; exit 0 ;;
    terminate)
      if [[ "${FAKE_HANG_WITH:-}" == "late-line" ]] && grep -q "^simctl launch .*--scene 4" "${FAKE_XCRUN_LOG}"; then
        printf 'late first line\n' >> "${FAKE_CONTAINER_DIR}/Library/Application Support/T850/DayScene/logs/T850.log"
      fi
      exit 0 ;;
    boot|bootstatus|uninstall|shutdown) exit 0 ;;
    install) [[ "${FAKE_INSTALL_FAIL:-}" == "1" ]] && exit 1 || exit 0 ;;
    get_app_container)
      _container_call="$(grep -c "^simctl get_app_container" "${FAKE_XCRUN_LOG}" || true)"
      if [[ "${FAKE_CONTAINER_ALWAYS_SLEEP:-}" == "1" ]]; then sleep 3; fi
      if [[ "${FAKE_DEAD_AFTER_LAUNCH:-}" == "1" ]] && grep -q "^simctl launch .*--scene 4" "${FAKE_XCRUN_LOG}"; then
        exec sleep 30
      fi
      if [[ "${FAKE_CONTAINER_SLEEP_FIRST:-}" == "1" && "${_container_call}" -eq 1 ]]; then sleep 3; fi
      if [[ "${FAKE_CONTAINER_FAIL_FIRST:-}" == "1" && "${_container_call}" -eq 1 ]]; then
        echo "fake xcrun: container not ready yet" >&2; exit 1
      fi
      [[ -n "${FAKE_CONTAINER_DIR:-}" ]] || { echo "fake xcrun: no container" >&2; exit 1; }
      printf '%s\n' "${FAKE_CONTAINER_DIR}"
      exit 0 ;;
    launch)
      kind="scene"
      if [[ "$*" == *"--game-selftest"* ]]; then kind="selftest"; fi
      count="$(grep -c "^simctl launch .*--game-selftest" "${FAKE_XCRUN_LOG}" || true)"
      if [[ "${kind}" == "scene" ]]; then
        count="$(grep -c "^simctl launch .*--scene 4" "${FAKE_XCRUN_LOG}" || true)"
      fi
      error17=0
      case "${FAKE_ERROR17:-}" in
        selftest-once) [[ "${kind}" == "selftest" && "${count}" -eq 1 ]] && error17=1 ;;
        scene-once) [[ "${kind}" == "scene" && "${count}" -eq 1 ]] && error17=1 ;;
        selftest-always) [[ "${kind}" == "selftest" ]] && error17=1 ;;
        scene-always) [[ "${kind}" == "scene" ]] && error17=1 ;;
      esac
      if [[ "${error17}" -eq 1 ]]; then
        printf 'Unable to establish FIFO for console output: Operation not permitted (Error 17, File exists)\n'
        exit "${FAKE_ERROR17_RC:-0}"
      fi
      if [[ "${FAKE_NO_APP:-}" == "1" ]]; then
        printf 'simctl launch failed before the app started\n'
        exit "${FAKE_LAUNCH_RC:-1}"
      fi

      support="${FAKE_CONTAINER_DIR}/Library/Application Support/T850/DayScene"
      own_log="${support}/logs/T850.log"
      dump_name="dumps_metal_f5_20270101_000000"
      dump_dir="${support}/${dump_name}"
      mkdir -p "${support}/logs"
      stamp='[00:00:00.000] [1:1] [0MB] [metal] [INFO ]'

      append_own() { printf '%s\n' "$1" >> "${own_log}"; }
      create_dump() {
        local dir="$1" f
        mkdir -p "${dir}"
        for f in RT_Dump_AdaptedLumCurrent.ppm RT_Dump_BackBuffer.ppm RT_Dump_Bloom.ppm \
          RT_Dump_Deferred.ppm RT_Dump_Extra16F.ppm RT_Dump_GBuffer_Albedo.ppm \
          RT_Dump_GBuffer_Depth.ppm RT_Dump_GBuffer_Emissive.ppm RT_Dump_GBuffer_GeoNormal.ppm \
          RT_Dump_GBuffer_Normals.ppm RT_Dump_GBuffer_PBR.ppm RT_Dump_GBuffer_Sheen.ppm \
          RT_Dump_GBuffer_SpecularOcclusion.ppm RT_Dump_HDR_Final.ppm RT_Dump_ShadowAccum.ppm \
          RT_Dump_ShadowMap_Depth.ppm; do
          printf 'P6\n1 1\n255\n\0\0\0' > "${dir}/${f}"
        done
        printf '\0\0\0\0' > "${dir}/RT_Dump_GBuffer_Emissive.rgba"
        printf '{\n  "frame": 5,\n  "scene": 4,\n  "api": "metal"\n}\n' > "${dir}/snapshot.json"
      }
      write_crash() {
        mkdir -p "${FAKE_CRASH_DIR:-${TMPDIR:-/tmp}}"
        cp "${FAKE_CRASH_SOURCE:?}" "${FAKE_CRASH_DIR}/DayScene-2027-01-01-000000.ips"
      }

      # A launch that hangs until the limit ends it, with or without a sign of the app.
      hang=0
      case "${FAKE_HANG:-}" in
        selftest-once) [[ "${kind}" == "selftest" && "${count}" -eq 1 ]] && hang=1 ;;
        scene-once) [[ "${kind}" == "scene" && "${count}" -eq 1 ]] && hang=1 ;;
        scene-always) [[ "${kind}" == "scene" ]] && hang=1 ;;
      esac
      if [[ "${hang}" -eq 1 ]]; then
        [[ "${FAKE_HANG_WITH:-}" != "process-id" ]] || printf 'com.t850.dayscene: 4242\n'
        case "${FAKE_HANG_WITH:-}" in
          own-line) append_own "${stamp} [App] iOS bundle='/fake'  (App.cpp:611)" ;;
          console-line) printf '%s\n' "${stamp} [App] iOS bundle='/fake'  (App.cpp:611)" ;;
          crash-line) printf '\n[CRASH] call stack:\n' ;;
          crash-report) write_crash ;;
        esac
        exec sleep 30
      fi

      if [[ "${kind}" == "selftest" ]]; then
        mode="${FAKE_SELFTEST_OWNLOG:-good}"
        case "${mode}" in
          missing) rm -f "${own_log}" ;;
          stale) : ;;
          ends_early)
            append_own "${stamp} [App] iOS launch arguments (3): /fake/DayScene --game-selftest --unattended  (App.cpp:590)"
            for i in $(seq 1 10); do append_own "${stamp} [GameSelfTest] PASS T-FAKE-${i}  (GameSelfTest.cpp:4894)"; done
            ;;
          fail)
            append_own "${stamp} [App] iOS launch arguments (3): /fake/DayScene --game-selftest --unattended  (App.cpp:590)"
            for i in $(seq 1 77); do append_own "${stamp} [GameSelfTest] PASS T-FAKE-${i}  (GameSelfTest.cpp:4894)"; done
            append_own "${stamp} [GameSelfTest] FAIL T-FAKE-78: fake failure  (GameSelfTest.cpp:4896)"
            append_own "${stamp} [GameSelfTest] Summary: 77 PASS, 1 FAIL  (GameSelfTest.cpp:4903)"
            ;;
          *)
            append_own "${stamp} [App] iOS launch arguments (3): /fake/DayScene --game-selftest --unattended  (App.cpp:590)"
            for i in $(seq 1 78); do append_own "${stamp} [GameSelfTest] PASS T-FAKE-${i}  (GameSelfTest.cpp:4894)"; done
            append_own "${stamp} [GameSelfTest] Summary: 78 PASS, 0 FAIL  (GameSelfTest.cpp:4903)"
            ;;
        esac
        console_mode="${FAKE_SELFTEST_CONSOLE:-good}"
        if [[ "${console_mode}" == "cut" ]]; then
          for i in $(seq 1 10); do printf 'PASS fake-selftest-%s\n' "${i}"; done
        elif [[ "${console_mode}" != "empty" ]]; then
          for i in $(seq 1 78); do printf 'PASS fake-selftest-%s\n' "${i}"; done
        fi
        if [[ "${FAKE_CRASH_KIND:-}" == "selftest" ]]; then write_crash; fi
      else
        mode="${FAKE_SCENE_OWNLOG:-good}"
        case "${mode}" in
          missing) rm -f "${own_log}" ;;
          stale) : ;;
          ends_early)
            append_own "${stamp} [App] iOS launch arguments (10): /fake/DayScene --api metal --unattended --scene 4 --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5  (App.cpp:590)"
            append_own "${stamp} [SceneFile] Loaded Scenes/HeightmapExample.t8scene (1 objects, 1 cameras, 1 lights)  (SceneFile.cpp:1)"
            for i in $(seq 1 50); do append_own "${stamp} SCENE-TAIL-$(printf '%02d' "${i}")  (Fake.cpp:1)"; done
            ;;
          bad_error)
            append_own "${stamp} [App] iOS launch arguments (10): /fake/DayScene --api metal --unattended --scene 4 --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5  (App.cpp:590)"
            append_own "${stamp} [SceneFile] Loaded Scenes/HeightmapExample.t8scene (1 objects, 1 cameras, 1 lights)  (SceneFile.cpp:1)"
            append_own "${stamp} [ERROR] Fake unexpected error  (Fake.cpp:1)"
            append_own "${stamp} RT dump complete -> ${dump_name}/ (16 files)  (FrameDumper.cpp:326)"
            ;;
          metal_skip)
            append_own "${stamp} [App] iOS launch arguments (10): /fake/DayScene --api metal --unattended --scene 4 --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5  (App.cpp:590)"
            append_own "${stamp} [ERROR] [Metal] Metal device initialization failed: no usable device  (MetalDriver.mm:1)"
            ;;
          *)
            append_own "${stamp} [App] iOS launch arguments (10): /fake/DayScene --api metal --unattended --scene 4 --sceneFile Scenes/HeightmapExample.t8scene --logLevel info --dump-frame 5  (App.cpp:590)"
            append_own "${stamp} [SceneFile] Loaded Scenes/HeightmapExample.t8scene (1 objects, 1 cameras, 1 lights)  (SceneFile.cpp:1)"
            append_own "${stamp} [FrameDumper] iOS dump directory '${dump_dir}'  (FrameDumper.cpp:1)"
            append_own "${stamp} RT dump complete -> ${dump_name}/ (16 files)  (FrameDumper.cpp:326)"
            ;;
        esac
        console_mode="${FAKE_SCENE_CONSOLE:-good}"
        if [[ "${console_mode}" == "cut" ]]; then
          printf '[metal] [INFO ] Fake scene launch output before the last block was lost\n'
        elif [[ "${console_mode}" == "empty" ]]; then
          :
        else
          printf '[metal] [INFO ] [SceneFile] Loaded Scenes/HeightmapExample.t8scene\n'
          printf '[metal] [INFO ] RT dump complete -> %s/ (16 files)\n' "${dump_name}"
        fi
        dump_mode="${FAKE_SCENE_DUMP:-good}"
        case "${dump_mode}" in
          missing|metal_skip) : ;;
          partial)
            create_dump "${dump_dir}"; rm -f "${dump_dir}/snapshot.json" ;;
          emptyfile)
            create_dump "${dump_dir}"; : > "${dump_dir}/RT_Dump_HDR_Final.ppm" ;;
          badppm)
            create_dump "${dump_dir}"; printf 'XX' > "${dump_dir}/RT_Dump_HDR_Final.ppm" ;;
          badsnapshot)
            create_dump "${dump_dir}"; printf '{\n  "frame": 4,\n  "scene": 4,\n  "api": "metal"\n}\n' > "${dump_dir}/snapshot.json" ;;
          disable_for_metal_skip) : ;;
          *) create_dump "${dump_dir}" ;;
        esac
        if [[ "${FAKE_CRASH_KIND:-}" == "scene" ]]; then write_crash; fi
        if [[ "${FAKE_SCENE_OWNLOG:-good}" == "metal_skip" ]]; then rm -rf "${dump_dir}"; fi
      fi
      exit "${FAKE_LAUNCH_RC:-0}" ;;
    *) exit 0 ;;
  esac
fi
exec "${FAKE_REAL_XCRUN:?}" "$@"
FAKE_XCRUN
chmod +x "${FAKE_BIN}/xcrun"

U17="A1B2C3D4-E5F6-4789-8ABC-DEF012345678"
U17B="B2C3D4E5-F607-489A-9BCD-EF1234567890"
U17E="22222222-2222-2222-2222-222222222222"
UIPAD="33333333-3333-3333-3333-333333333333"
UIPAD_PRO="C3D4E5F6-0718-49AB-ACDE-F12345678901"
U18="44444444-4444-4444-4444-444444444444"
write_devices() {
  local _file="$1"; shift
  { printf '== Devices ==\n-- iOS 27.3 --\n'; printf '%s\n' "$@"; } > "${_file}"
}

assert_contains() {
  grep -Fq -- "$2" "$1" || { printf 'FAIL %s: %s missing from %s:\n' "$3" "$2" "$1"; cat "$1" >&2; exit 1; }
}
assert_xcrun_has() {
  grep -Eq -- "$1" "${FAKE_XCRUN_LOG}" || { printf 'FAIL %s: xcrun log missing /%s/:\n' "$2" "$1"; cat "${FAKE_XCRUN_LOG}" >&2; exit 1; }
}
assert_xcrun_lacks() {
  if grep -Eq -- "$1" "${FAKE_XCRUN_LOG}"; then
    printf 'FAIL %s: xcrun log unexpectedly has /%s/:\n' "$2" "$1"; cat "${FAKE_XCRUN_LOG}" >&2; exit 1
  fi
}

assert_not_contains() {
  if grep -Fq -- "$2" "$1"; then
    printf 'FAIL %s: %s unexpectedly present in %s:\n' "$3" "$2" "$1"; cat "$1" >&2; exit 1
  fi
}
assert_launch_count() {
  local _kind="$1" _want="$2" _name="$3" _got
  if [[ "${_kind}" == "selftest" ]]; then
    _got="$(grep -c '^simctl launch .*--game-selftest' "${FAKE_XCRUN_LOG}" || true)"
  else
    _got="$(grep -c '^simctl launch .*--scene 4' "${FAKE_XCRUN_LOG}" || true)"
  fi
  if [[ "${_got}" -ne "${_want}" ]]; then
    printf 'FAIL %s: expected %s %s launch(es), got %s:\n' "${_name}" "${_want}" "${_kind}" "${_got}"
    cat "${FAKE_XCRUN_LOG}" >&2; exit 1
  fi
}

# Fake crash report used by the crash-report cases (two-part .ips JSON).
cat > "${WORK}/fake-crash.ips" <<'IPS'
{"app_name":"DayScene","timestamp":"2027-01-01 00:00:00.00 -0800","bug_type":"309"}
{
  "exception" : {"codes":"0x0000000000000001, 0x0000000000000008","rawCodes":[1,8],"type":"EXC_BAD_ACCESS","signal":"SIGSEGV","subtype":"KERN_INVALID_ADDRESS at 0x8"},
  "faultingThread" : 1,
  "threads" : [
    {"id":1,"queue":"com.apple.main-thread","frames":[{"symbol":"main"}]},
    {"triggered":true,"id":2,"queue":"com.apple.Metal.completion","frames":[{"symbol":"MetalCompletion"},{"symbol":"kernel"}]}
  ]
}
IPS

if ! grep -Fq 'T850_IOS_SIM_CRASH_WAIT:-20' "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh"; then
  echo "FAIL SmokeTestIOS.sh does not default the crash report wait to 20 s" >&2
  exit 1
fi

# $1 name, $2 devices file, $3 expected exit class (0 or nonzero); rest are
# extra SmokeTestIOS.sh arguments. Leaves stdout in $WORK/out.log.
# FAKE_* scenario variables set by the caller are passed through the environment.
run_smoke_case() {
  local _name="$1" _devices="$2" _expect="$3"; shift 3
  : > "${FAKE_XCRUN_LOG}"
  rm -rf "${WORK}/container" "${WORK}/crash"
  if [[ "${KEEP_FAILART:-0}" != "1" ]]; then
    rm -rf "${WORK}/failart"
  fi
  mkdir -p "${WORK}/container" "${WORK}/crash" "${WORK}/failart"
  local _rc=0
  : > "${WORK}/summary.md"
  FAKE_DEVICES_FILE="${_devices}" FAKE_INSTALL_FAIL="${FAKE_INSTALL_FAIL:-}" \
    FAKE_HANG="${FAKE_HANG:-}" FAKE_HANG_WITH="${FAKE_HANG_WITH:-}" \
    FAKE_DEAD_AFTER_LAUNCH="${FAKE_DEAD_AFTER_LAUNCH:-}" GITHUB_STEP_SUMMARY="${WORK}/summary.md" \
    FAKE_CONTAINER_DIR="${WORK}/container" FAKE_CRASH_DIR="${WORK}/crash" \
    FAKE_CRASH_SOURCE="${WORK}/fake-crash.ips" \
    FAKE_SELFTEST_OWNLOG="${FAKE_SELFTEST_OWNLOG:-}" \
    FAKE_SCENE_OWNLOG="${FAKE_SCENE_OWNLOG:-}" \
    FAKE_SELFTEST_CONSOLE="${FAKE_SELFTEST_CONSOLE:-}" \
    FAKE_SCENE_CONSOLE="${FAKE_SCENE_CONSOLE:-}" \
    FAKE_SCENE_DUMP="${FAKE_SCENE_DUMP:-}" \
    FAKE_ERROR17="${FAKE_ERROR17:-}" FAKE_ERROR17_RC="${FAKE_ERROR17_RC:-}" \
    FAKE_CRASH_KIND="${FAKE_CRASH_KIND:-}" FAKE_NO_APP="${FAKE_NO_APP:-}" \
    FAKE_LAUNCH_RC="${FAKE_LAUNCH_RC:-}" \
    FAKE_CONTAINER_SLEEP_FIRST="${FAKE_CONTAINER_SLEEP_FIRST:-}" \
    FAKE_CONTAINER_FAIL_FIRST="${FAKE_CONTAINER_FAIL_FIRST:-}" \
    FAKE_CONTAINER_ALWAYS_SLEEP="${FAKE_CONTAINER_ALWAYS_SLEEP:-}" \
    T850_IOS_SIM_CRASH_DIR="${WORK}/crash" \
    T850_IOS_SIM_CRASH_WAIT="${TEST_CRASH_WAIT:-0}" \
    T850_IOS_SMOKE_ARTIFACTS="${WORK}/failart" \
    PATH="${FAKE_BIN}:${PATH}" \
    env -u CI bash "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh" \
    --app "${FAKE_APP}" --timeout 30 --launch-timeout 30 --setup-timeout "${SMOKE_SETUP_TIMEOUT:-30}" "$@" \
    > "${WORK}/out.log" 2>&1 || _rc=$?
  if [[ "${_expect}" == "0" && "${_rc}" -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s:\n' "${_name}" "${_rc}"; cat "${WORK}/out.log" >&2; exit 1
  fi
  if [[ "${_expect}" == "nonzero" && "${_rc}" -eq 0 ]]; then
    printf 'FAIL %s: expected nonzero exit:\n' "${_name}"; cat "${WORK}/out.log" >&2; exit 1
  fi
  printf 'ok - %s (exit %s)\n' "${_name}" "${_rc}"
}

# (a) One iPhone already booted, no --device: use it, no boot, no shutdown.
DEV_A="${WORK}/devices-a.txt"
write_devices "${DEV_A}" \
  "    iPhone 18 Pro (${U18}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Shutdown) " \
  "    iPhone 17 (${U17}) (Booted) " \
  "    iPad (${UIPAD}) (Shutdown) "
run_smoke_case "booted iPhone used, no boot/shutdown" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17})" "booted iPhone used"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "booted iPhone used"
assert_xcrun_lacks '^simctl shutdown ' "booted iPhone used"
assert_xcrun_has "^simctl install ${U17} " "booted iPhone used"

# Container-query retry cases (setup limit, not a fixed 30 s): the first
# get_app_container call sleeps past a 1 s setup limit (alarm) or fails,
# the retry must succeed; when every call sleeps past the limit the error
# must say "timed out after 1 s" and only then fail.
SMOKE_SETUP_TIMEOUT=1 FAKE_CONTAINER_SLEEP_FIRST=1 \
  run_smoke_case "container query retries after setup-limit alarm" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "get_app_container timed out after 1 s" "container retry after alarm"
FAKE_CONTAINER_FAIL_FIRST=1 \
  run_smoke_case "container query retries after first failure" "${DEV_A}" 0
SMOKE_SETUP_TIMEOUT=1 FAKE_CONTAINER_ALWAYS_SLEEP=1 \
  run_smoke_case "container query fails only after 3 setup-limit timeouts" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "timed out after 1 s per attempt, 3 attempts" "container all-timeouts"

# (b) Nothing booted: fresh fallback boots iPhone 17e first and shuts it
# down. iPhone 17 is listed first so the 17e preference is not just order.
DEV_B="${WORK}/devices-b.txt"
write_devices "${DEV_B}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Shutdown) " \
  "    iPad (${UIPAD}) (Shutdown) "
run_smoke_case "none booted boots and shuts down iPhone 17e" "${DEV_B}" 0
assert_contains "${WORK}/out.log" "Using Simulator device 'iPhone 17e' (${U17E})" "none booted"
assert_xcrun_has "^simctl boot ${U17E}\$" "none booted"
assert_xcrun_has "^simctl shutdown ${U17E}\$" "none booted"

# (c) --device naming a booted device: use it even when another is booted.
DEV_C="${WORK}/devices-c.txt"
write_devices "${DEV_C}" \
  "    iPhone 17e (${U17E}) (Booted) " \
  "    iPhone 17 (${U17}) (Booted) "
run_smoke_case "--device picks the named booted device" "${DEV_C}" 0 --device "iPhone 17"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17}) selected with --device" "--device booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device booted"
assert_xcrun_lacks '^simctl shutdown ' "--device booted"

# (d) --device target not booted while another is: stop, do not boot a second.
DEV_D="${WORK}/devices-d.txt"
write_devices "${DEV_D}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Booted) "
run_smoke_case "--device not booted with another booted stops" "${DEV_D}" nonzero --device "iPhone 17"
assert_contains "${WORK}/out.log" "selected with --device is not booted" "--device not booted"
assert_contains "${WORK}/out.log" "'iPhone 17e' (${U17E}) is already booted" "--device not booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device not booted"

# (e) --device target not booted and none booted: boot it and shut it down.
DEV_E="${WORK}/devices-e.txt"
write_devices "${DEV_E}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17e (${U17E}) (Shutdown) "
run_smoke_case "--device not booted with none booted boots it" "${DEV_E}" 0 --device "iPhone 17"
assert_xcrun_has "^simctl boot ${U17}\$" "--device sole"
assert_xcrun_has "^simctl shutdown ${U17}\$" "--device sole"

# (f) Two booted, no --device: take the first iPhone in list order and name it.
DEV_F="${WORK}/devices-f.txt"
write_devices "${DEV_F}" \
  "    iPhone 17e (${U17E}) (Booted) " \
  "    iPhone 17 (${U17}) (Booted) "
run_smoke_case "two booted picks first iPhone" "${DEV_F}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17e' (${U17E})" "two booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "two booted"
assert_xcrun_lacks '^simctl shutdown ' "two booted"

# (g) --device by UDID, case-insensitively.
DEV_G="${WORK}/devices-g.txt"
write_devices "${DEV_G}" \
  "    iPhone 17 (${U17}) (Booted) "
run_smoke_case "--device by lowercase UDID" "${DEV_G}" 0 --device "a1b2c3d4-e5f6-4789-8abc-def012345678"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17}) selected with --device" "--device UDID"
assert_xcrun_lacks '^simctl shutdown ' "--device UDID"

# (h) Unknown --device: clear error, no boot.
DEV_H="${WORK}/devices-h.txt"
write_devices "${DEV_H}" \
  "    iPhone 17 (${U17}) (Shutdown) "
run_smoke_case "unknown --device errors" "${DEV_H}" nonzero --device "iPhone 99"
assert_contains "${WORK}/out.log" "No available iOS Simulator device matches --device 'iPhone 99'" "unknown --device"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "unknown --device"

# (i) Booted parenthesised iPad only, no --device: use it, no second boot.
DEV_I="${WORK}/devices-i.txt"
write_devices "${DEV_I}" \
  "    iPhone 17e (${U17E}) (Shutdown) " \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPad (A16) (${UIPAD}) (Booted) " \
  "    iPad Pro 13-inch (M5) (${UIPAD_PRO}) (Shutdown) "
run_smoke_case "booted iPad (A16) used, no boot/shutdown" "${DEV_I}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPad (A16)' (${UIPAD})" "booted iPad (A16)"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "booted iPad (A16)"
assert_xcrun_lacks '^simctl shutdown ' "booted iPad (A16)"
assert_xcrun_has "^simctl install ${UIPAD} " "booted iPad (A16)"

# (j) --device by a parenthesised name, booted: use it, no boot/shutdown.
run_smoke_case "--device iPad (A16) booted" "${DEV_I}" 0 --device "iPad (A16)"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPad (A16)' (${UIPAD}) selected with --device" "--device iPad (A16)"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device iPad (A16)"
assert_xcrun_lacks '^simctl shutdown ' "--device iPad (A16)"

# (k) --device parenthesised name not booted while an iPhone is: stop, no boot.
DEV_K="${WORK}/devices-k.txt"
write_devices "${DEV_K}" \
  "    iPhone 17 (${U17}) (Booted) " \
  "    iPad (A16) (${UIPAD}) (Shutdown) "
run_smoke_case "--device iPad (A16) not booted stops" "${DEV_K}" nonzero --device "iPad (A16)"
assert_contains "${WORK}/out.log" "selected with --device is not booted" "--device iPad (A16) not booted"
assert_contains "${WORK}/out.log" "'iPhone 17' (${U17}) is already booted" "--device iPad (A16) not booted"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "--device iPad (A16) not booted"

# (l) Booted parenthesised iPad Pro only, no --device: use it, no boot.
DEV_L="${WORK}/devices-l.txt"
write_devices "${DEV_L}" \
  "    iPad Pro 13-inch (M5) (${UIPAD_PRO}) (Booted) " \
  "    iPhone 17 (${U17}) (Shutdown) "
run_smoke_case "booted iPad Pro 13-inch (M5) used" "${DEV_L}" 0
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPad Pro 13-inch (M5)' (${UIPAD_PRO})" "booted iPad Pro"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "booted iPad Pro"
assert_xcrun_lacks '^simctl shutdown ' "booted iPad Pro"

# (m) Duplicate names: --device prefers the booted copy.
DEV_M="${WORK}/devices-m.txt"
write_devices "${DEV_M}" \
  "    iPhone 17 (${U17}) (Shutdown) " \
  "    iPhone 17 (${U17B}) (Booted) "
run_smoke_case "--device prefers booted duplicate name" "${DEV_M}" 0 --device "iPhone 17"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17B}) selected with --device" "duplicate names"
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "duplicate names"
assert_xcrun_lacks '^simctl shutdown ' "duplicate names"

# (n) Lowercase device name matches.
run_smoke_case "--device by lowercase name" "${DEV_G}" 0 --device "iphone 17"
assert_contains "${WORK}/out.log" "Using already booted Simulator device 'iPhone 17' (${U17}) selected with --device" "lowercase name"

# (o) --device "" is a clear error before any device work.
run_smoke_case "--device empty errors" "${DEV_H}" nonzero --device ""
assert_contains "${WORK}/out.log" "--device requires a non-empty simulator name or UDID." "empty --device"

# (p) Install failure after the script booted a device: shut it down.
FAKE_INSTALL_FAIL=1
run_smoke_case "script-booted failure shuts down" "${DEV_B}" nonzero
assert_xcrun_has "^simctl boot ${U17E}\$" "script-booted failure"
assert_xcrun_has "^simctl shutdown ${U17E}\$" "script-booted failure"
FAKE_INSTALL_FAIL=
# (q) Install failure on a pre-booted device: leave it booted.
FAKE_INSTALL_FAIL=1
run_smoke_case "pre-booted failure leaves it booted" "${DEV_A}" nonzero
assert_xcrun_lacks '^simctl boot [0-9A-Fa-f-]' "pre-booted failure"
assert_xcrun_lacks '^simctl shutdown ' "pre-booted failure"
FAKE_INSTALL_FAIL=

# --- Own-log / dump / crash-report decision tests (fake xcrun) ------------
# A good run decides PASS from the app's own log, dump files and no crash report;
# the console/exit code are logged but not trusted.
run_smoke_case "good own log and dump" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "PASS iOS Simulator smoke" "good run"
assert_contains "${WORK}/out.log" "own log PASS=78 FAIL=0" "good run"
assert_contains "${WORK}/out.log" "18 files" "good run"
assert_xcrun_has "^simctl get_app_container ${U17} " "good run"
assert_launch_count selftest 1 "good run"
assert_launch_count scene 1 "good run"

# Missing/earlier own log fails even when simctl returned 0 and the console and
# dump files are complete; the last 40 lines are printed.
FAKE_SCENE_OWNLOG=ends_early run_smoke_case "simctl exit 0 despite own log ending early" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "own log ends earlier" "own log ends early"
assert_contains "${WORK}/out.log" "No new DayScene crash report was found." "own log ends early"
assert_contains "${WORK}/out.log" "Last 40 lines of the app's own log" "own log ends early"
assert_contains "${WORK}/out.log" "SCENE-TAIL-50" "own log ends early"
assert_not_contains "${WORK}/out.log" "SCENE-TAIL-01" "own log ends early"
assert_launch_count scene 1 "own log ends early"

# simctl returning nonzero is not trusted either: the own log and dump decide PASS.
FAKE_LAUNCH_RC=5 run_smoke_case "simctl nonzero exit with complete own log passes" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "PASS iOS Simulator smoke" "simctl nonzero good"

# Missing or stale own log (no lines from this launch) fails.
FAKE_SCENE_OWNLOG=missing run_smoke_case "missing own log fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "app's own log is missing" "missing own log"
FAKE_SCENE_OWNLOG=stale run_smoke_case "stale own log fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "no lines from this launch" "stale own log"
assert_contains "${WORK}/out.log" "No new DayScene crash report was found." "stale own log"

# Cut console output still passes from the own log/dump and logs one clear line.
FAKE_SCENE_CONSOLE=cut run_smoke_case "cut scene console passes" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "Console text was cut" "cut scene console"
assert_contains "${WORK}/out.log" "PASS iOS Simulator smoke" "cut scene console"
FAKE_SELFTEST_CONSOLE=cut run_smoke_case "cut selftest console passes" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "Console text was cut before the self-test" "cut selftest console"
assert_contains "${WORK}/out.log" "PASS iOS Simulator smoke" "cut selftest console"

# The self-test rule uses the own log, not the console or exit code.
FAKE_SELFTEST_OWNLOG=ends_early run_smoke_case "selftest own log earlier fails despite console" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "expected 78 PASS / 0 FAIL in the app's own log" "selftest own log earlier"
assert_contains "${WORK}/out.log" "Last 40 lines of the app's own log" "selftest own log earlier"
assert_launch_count selftest 1 "selftest own log earlier"
FAKE_SELFTEST_OWNLOG=missing run_smoke_case "selftest own log missing fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "app's own log is missing" "selftest own log missing"
FAKE_SELFTEST_OWNLOG=fail run_smoke_case "selftest own log failure fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "got 77 PASS / 1 FAIL" "selftest own log fail"

# Dump files must all be present, non-empty and valid for frame 5 scene 4.
FAKE_SCENE_DUMP=missing run_smoke_case "missing dump dir fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "dump directory is missing" "missing dump dir"
FAKE_SCENE_DUMP=partial run_smoke_case "partial dump fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "dump is incomplete: missing or empty snapshot.json" "partial dump"
FAKE_SCENE_DUMP=emptyfile run_smoke_case "empty dump file fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "missing or empty RT_Dump_HDR_Final.ppm" "empty dump file"
FAKE_SCENE_DUMP=badppm run_smoke_case "non-PPM dump file fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "is not a PPM image" "non-PPM dump file"
FAKE_SCENE_DUMP=badsnapshot run_smoke_case "wrong-frame snapshot fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "snapshot.json is not the frame 5" "wrong-frame snapshot"

FAKE_SCENE_OWNLOG=bad_error run_smoke_case "unexpected error line fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "unexpected [ERROR]" "unexpected error line"

# A new crash report fails even with complete own log and dump; its exception,
# crashed thread and the last 40 own-log lines are printed and copied.
FAKE_CRASH_KIND=scene run_smoke_case "new crash report fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "a new DayScene crash report appeared" "crash report"
assert_contains "${WORK}/out.log" "Exception:" "crash report"
assert_contains "${WORK}/out.log" "EXC_BAD_ACCESS" "crash report"
assert_contains "${WORK}/out.log" "Crashed thread: index 1" "crash report"
assert_contains "${WORK}/out.log" "MetalCompletion" "crash report"
assert_contains "${WORK}/out.log" "Last 40 lines of the app's own log" "crash report"
[[ -f "${WORK}/failart/T850.log" ]] || { echo "FAIL crash report: own log not copied to failure artifacts" >&2; cat "${WORK}/out.log" >&2; exit 1; }
ls "${WORK}/failart"/DayScene-*.ips >/dev/null 2>&1 || { echo "FAIL crash report: report not copied to failure artifacts" >&2; ls -la "${WORK}/failart" >&2; exit 1; }

# A foreign file in an existing T850_IOS_SMOKE_ARTIFACTS folder survives a failure run;
# only the script's own files are replaced.
printf 'keep me\n' > "${WORK}/failart/user-notes.txt"
KEEP_FAILART=1 FAKE_SELFTEST_OWNLOG=fail run_smoke_case "failure artifacts keep foreign files" "${DEV_A}" nonzero
[[ -f "${WORK}/failart/user-notes.txt" ]] && [[ "$(cat "${WORK}/failart/user-notes.txt")" == "keep me" ]] || {
  echo "FAIL failure artifacts: foreign file in T850_IOS_SMOKE_ARTIFACTS was removed" >&2; ls -la "${WORK}/failart" >&2; exit 1; }
[[ -f "${WORK}/failart/T850.log" ]] || { echo "FAIL failure artifacts: own log missing after foreign-file case" >&2; exit 1; }
FAKE_CRASH_KIND=selftest run_smoke_case "selftest crash report fails" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "Simulator --game-selftest: a new DayScene crash report appeared" "selftest crash"
assert_contains "${WORK}/out.log" "Crashed thread: index 1" "selftest crash"

# No usable Metal device skips only the scene step and exits 0.
FAKE_SCENE_OWNLOG=metal_skip run_smoke_case "Metal device skip" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "[SKIP] iOS Simulator Metal smoke skipped" "Metal skip"
assert_contains "${WORK}/out.log" "own log PASS=78 FAIL=0" "Metal skip"

# FIFO error 17 from simctl itself retries the launch once and logs it.
FAKE_ERROR17=selftest-once run_smoke_case "error 17 retries selftest once" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "simctl failed before the app started" "error17 selftest"
assert_contains "${WORK}/out.log" "starting once more" "error17 selftest"
assert_launch_count selftest 2 "error17 selftest"
assert_launch_count scene 1 "error17 selftest"
FAKE_ERROR17=scene-once run_smoke_case "error 17 retries scene once" "${DEV_A}" 0
assert_contains "${WORK}/out.log" "starting once more" "error17 scene"
assert_launch_count scene 2 "error17 scene"
FAKE_ERROR17=selftest-always run_smoke_case "error 17 retries only once" "${DEV_A}" nonzero
assert_contains "${WORK}/out.log" "starting once more" "error17 always"
assert_launch_count selftest 2 "error17 always"
assert_contains "${WORK}/out.log" "app's own log is missing" "error17 always"

# Other simctl failures do not retry (launch count stays 1).
FAKE_NO_APP=1 run_smoke_case "generic simctl failure does not retry" "${DEV_A}" nonzero
assert_launch_count selftest 1 "generic simctl failure"
assert_contains "${WORK}/out.log" "app's own log is missing" "generic simctl failure"

# --- Hard limit of t850_run_bounded (ci_env.sh) -----------------------------
# $1 name, $2 expected exit code, $3 and $4 shortest and longest time in seconds,
# $5 limit; the rest is the command. Its output is in $WORK/bounded.log.
bounded_case() {
  local _name="$1" _want="$2" _min="$3" _max="$4" _limit="$5" _rc=0 _start="${SECONDS}" _took
  shift 5
  bash -c 'set -euo pipefail; source "$1"; shift; t850_run_bounded "$@"' _ \
    "${SOURCE_ROOT}/scripts/macos/ci_env.sh" "${_limit}" "${WORK}/bounded.log" "$@" \
    > "${WORK}/bounded-out.log" 2>&1 || _rc=$?
  _took=$((SECONDS - _start))
  if [[ "${_rc}" -ne "${_want}" || "${_took}" -lt "${_min}" || "${_took}" -gt "${_max}" ]]; then
    printf 'FAIL %s: exit %s after %s s, expected exit %s after %s to %s s\n' \
      "${_name}" "${_rc}" "${_took}" "${_want}" "${_min}" "${_max}" >&2
    cat "${WORK}/bounded-out.log" "${WORK}/bounded.log" >&2; exit 1
  fi
  printf 'ok - %s (exit %s, %s s)\n' "${_name}" "${_rc}" "${_took}"
}
assert_process_ended() {
  local _pid
  _pid="$(sed -n 's/^child //p' "${WORK}/bounded.log")"
  if [[ -z "${_pid}" ]] || kill -0 "${_pid}" 2>/dev/null; then
    echo "FAIL $1: the child process '${_pid}' of the command still runs" >&2; exit 1
  fi
}
bounded_case "time limit keeps the exit code and both output streams" 7 0 5 20 \
  bash -c 'echo to-stdout; echo to-stderr >&2; exit 7'
assert_contains "${WORK}/bounded.log" "to-stdout" "bounded output"
assert_contains "${WORK}/bounded.log" "to-stderr" "bounded output"
bounded_case "time limit reports a signal of the command" 143 0 5 20 bash -c 'kill -TERM $$'
bounded_case "time limit reports a missing command" 127 0 5 20 "${WORK}/no-such-command"
bounded_case "time limit ends a command that ignores SIGALRM and SIGTERM" 142 6 10 1 \
  bash -c 'trap "" ALRM TERM; echo "child $$"; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do sleep 1; done'
assert_process_ended "ignored signals"
assert_contains "${WORK}/bounded-out.log" "Limit of 1 s reached" "ignored signals"
assert_contains "${WORK}/bounded-out.log" "ended by KILL" "ignored signals"
bounded_case "time limit ends the child of a command" 142 1 4 1 \
  bash -c 'sleep 30 & echo "child $!"; wait'
assert_process_ended "child of a command"
# Ctrl-C reaches the script, this helper and the command, and the EXIT trap still runs.
python3 - "${SOURCE_ROOT}/scripts/macos/ci_env.sh" "${WORK}/bounded.log" > "${WORK}/bounded-out.log" <<'PY_INT'
import os, signal, subprocess, sys, time
script = '''set -euo pipefail; source "$1"; trap 'echo trap-ran' EXIT
t850_run_bounded 20 "$2" bash -c 'sleep 30 & echo "child $!"; wait' || echo "went-on $?"'''
open(sys.argv[2], "w").close()
run = subprocess.Popen(["bash", "-c", script, "_"] + sys.argv[1:3], stdout=subprocess.PIPE, start_new_session=True)
start = time.time()
while "child" not in open(sys.argv[2]).read() and time.time() - start < 10:
    time.sleep(0.05)
os.killpg(run.pid, signal.SIGINT)
print(run.communicate()[0].decode(), "status", run.returncode, "fast", time.time() - start < 10)
PY_INT
assert_contains "${WORK}/bounded-out.log" "trap-ran" "Ctrl-C"
assert_contains "${WORK}/bounded-out.log" "status -2 fast True" "Ctrl-C"
assert_not_contains "${WORK}/bounded-out.log" "went-on" "Ctrl-C"
assert_process_ended "Ctrl-C"
printf 'ok - Ctrl-C ends the script and the command under a time limit\n'

# --- One retry of a launch that never started the app -----------------------
NEVER_STARTED="the app never started; the machine or Simulator was stuck"
OWN_LOG_FILE="${WORK}/container/Library/Application Support/T850/DayScene/logs/T850.log"

# Normal run: no retry and no word about one.
run_smoke_case "normal run has no retry" "${DEV_A}" 0
assert_launch_count selftest 1 "normal run"
assert_launch_count scene 1 "normal run"
assert_not_contains "${WORK}/out.log" "retry" "normal run"
assert_not_contains "${WORK}/summary.md" "retry" "normal run"

# Hang before the app starts, then a normal launch. The own log already has the lines
# of the self-test; they must not count as lines of the scene launch.
FAKE_HANG=scene-once run_smoke_case "stuck scene launch is repeated once" "${DEV_A}" 0 --timeout 2
assert_launch_count selftest 1 "stuck scene"
assert_launch_count scene 2 "stuck scene"
assert_contains "${WORK}/summary.md" "one launch retry was needed: in the first --scene 4 launch the app never started (no line from the app within 2 s)" "stuck scene"
assert_contains "${WORK}/summary.md" "**PASS**" "stuck scene"
assert_contains "${WORK}/out.log" "(launch exit 0); one launch retry was needed" "stuck scene"
assert_contains "${OWN_LOG_FILE}" "[GameSelfTest] Summary: 78 PASS, 0 FAIL" "stuck scene"
assert_xcrun_lacks '^simctl (boot|shutdown) ' "stuck scene"
FAKE_HANG=selftest-once run_smoke_case "stuck self-test launch is repeated once" "${DEV_A}" 0 --launch-timeout 2
assert_launch_count selftest 2 "stuck self-test"
assert_contains "${WORK}/summary.md" "in the first --game-selftest launch the app never started" "stuck self-test"

# Two hangs before the start: failure with its own text, no third launch.
FAKE_HANG=scene-always FAKE_HANG_WITH=process-id \
  run_smoke_case "second stuck launch fails" "${DEV_A}" nonzero --timeout 2
assert_launch_count scene 2 "second stuck launch"
assert_contains "${WORK}/out.log" "Simulator --scene 4: ${NEVER_STARTED}" "second stuck launch"
assert_contains "${WORK}/summary.md" "${NEVER_STARTED}" "second stuck launch"
assert_contains "${WORK}/failart/failure-reason.txt" "${NEVER_STARTED}" "second stuck launch"
assert_contains "${WORK}/out.log" "but simctl reported a process" "second stuck launch"

# Any sign of the app means no retry: a line in the own log, also one that arrives after
# the limit, a line or a crash line in the console text, a crash report.
for _sign in own-line late-line console-line crash-line crash-report; do
  FAKE_HANG=scene-once FAKE_HANG_WITH="${_sign}" \
    run_smoke_case "hang with ${_sign} is not repeated" "${DEV_A}" nonzero --timeout 2
  assert_launch_count scene 1 "hang with ${_sign}"
  assert_not_contains "${WORK}/out.log" "${NEVER_STARTED}" "hang with ${_sign}"
  assert_not_contains "${WORK}/summary.md" "retry" "hang with ${_sign}"
done

# The Simulator does not answer after the hang: restart it only when the script booted it.
FAKE_HANG=scene-once FAKE_DEAD_AFTER_LAUNCH=1 \
  run_smoke_case "script-booted Simulator is restarted for the retry" "${DEV_B}" 0 --timeout 2 --setup-timeout 2
assert_launch_count scene 2 "restart"
assert_contains "${WORK}/summary.md" "did not answer and was restarted" "restart"
RESTART_ORDER="$(sed -nE 's/^simctl (boot|bootstatus|shutdown|launch) .*/\1/p' "${FAKE_XCRUN_LOG}" | tr '\n' ' ')"
[[ "${RESTART_ORDER}" == "boot bootstatus launch launch shutdown boot bootstatus launch shutdown " ]] || {
  echo "FAIL restart: unexpected order of calls: ${RESTART_ORDER}" >&2; exit 1; }
FAKE_HANG=scene-once FAKE_DEAD_AFTER_LAUNCH=1 \
  run_smoke_case "Simulator of the developer is not shut down" "${DEV_A}" nonzero --timeout 2 --setup-timeout 2
assert_launch_count scene 1 "developer Simulator"
assert_xcrun_lacks '^simctl (boot|shutdown) ' "developer Simulator"
assert_contains "${WORK}/out.log" "${NEVER_STARTED}" "developer Simulator"
assert_contains "${WORK}/out.log" "this script did not boot it, so it was not shut down" "developer Simulator"

# No retry when it could not end inside the total limit.
FAKE_HANG=scene-once run_smoke_case "no retry without enough time" "${DEV_A}" nonzero --timeout 2 --total-timeout 100
assert_launch_count scene 1 "no time"
assert_contains "${WORK}/out.log" "${NEVER_STARTED}" "no time"
assert_contains "${WORK}/out.log" "no time for a retry" "no time"

# Crash report wait: the cap is honoured (test override, default is 20 s checked above).
_TEST_START="${SECONDS}"
TEST_CRASH_WAIT=1 run_smoke_case "crash report wait cap" "${DEV_A}" 0
_TEST_ELAPSED=$((SECONDS - _TEST_START))
if [[ "${_TEST_ELAPSED}" -lt 2 || "${_TEST_ELAPSED}" -gt 12 ]]; then
  echo "FAIL crash report wait cap: expected about 2 s (1 s per launch), took ${_TEST_ELAPSED} s" >&2
  cat "${WORK}/out.log" >&2
  exit 1
fi
assert_contains "${WORK}/out.log" "No new DayScene crash report appeared within 1 s." "crash wait cap"

# Real list: every `simctl list devices available` line must parse with the

# script's own DEVICE_LINE_RE into name/UDID/state, including names with
# parentheses. Read-only; no Simulator is booted or shut down.
if command -v xcrun >/dev/null 2>&1; then
  PARSE_RE="$(sed -n "s/^DEVICE_LINE_RE='\(.*\)'$/\1/p" "${SOURCE_ROOT}/scripts/ios/SmokeTestIOS.sh")"
  [[ -n "${PARSE_RE}" ]] || { echo "FAIL could not extract DEVICE_LINE_RE" >&2; exit 1; }
  RAW_LIST="$(xcrun simctl list devices available 2>/dev/null)" || { echo "FAIL real simctl list failed" >&2; exit 1; }
  TOTAL_LINES="$(printf '%s\n' "${RAW_LIST}" | grep -cE '^[[:space:]]+[^ ].* \([0-9A-Fa-f-]{36}\) \(' || true)"
  PARSED_LINES=0; PARSE_SEEN_PAREN=0
  while IFS= read -r _raw_line; do
    [[ "${_raw_line}" =~ ${PARSE_RE} ]] || continue
    _parsed_name="${BASH_REMATCH[1]}"; _parsed_udid="${BASH_REMATCH[2]}"; _parsed_state="${BASH_REMATCH[3]}"
    PARSED_LINES=$((PARSED_LINES + 1))
    [[ "${_parsed_udid}" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]] || \
      { echo "FAIL real list line parsed a non-UDID: ${_raw_line}" >&2; exit 1; }
    [[ "${_parsed_state}" == "Booted" || "${_parsed_state}" == "Shutdown" || "${_parsed_state}" == "Shutting Down" || "${_parsed_state}" == "Booting" ]] || \
      { echo "FAIL real list line parsed a bad state: ${_raw_line}" >&2; exit 1; }
    [[ "${_parsed_name}" == *"("* ]] && PARSE_SEEN_PAREN=1
  done <<< "${RAW_LIST}"
  if [[ "${TOTAL_LINES}" -lt 1 || "${PARSED_LINES}" -ne "${TOTAL_LINES}" ]]; then
    echo "FAIL real simctl list: parsed ${PARSED_LINES} of ${TOTAL_LINES} device lines" >&2
    printf '%s\n' "${RAW_LIST}" >&2
    exit 1
  fi
  if grep -q 'iPad (' <<< "${RAW_LIST}" && [[ "${PARSE_SEEN_PAREN}" -ne 1 ]]; then
    echo "FAIL real simctl list has a parenthesised name that did not parse" >&2
    exit 1
  fi
  printf 'ok - real simctl list parses %s/%s device lines\n' "${PARSED_LINES}" "${TOTAL_LINES}"
fi

# --- RunIOSSimulator.sh: booted-first, never a second Simulator, left booted --
RUN_SIM="${SOURCE_ROOT}/scripts/ios/RunIOSSimulator.sh"
grep -Fq -- "--device NAME_OR_UDID" < <(bash "${RUN_SIM}" --help) || {
  echo "FAIL RunIOSSimulator.sh --help does not document --device" >&2; exit 1; }
grep -Fq -- "--no-open" < <(bash "${RUN_SIM}" --help) || {
  echo "FAIL RunIOSSimulator.sh --help does not document --no-open" >&2; exit 1; }

run_sim_case() {
  local _name="$1" _devices="$2" _expect="$3"; shift 3
  : > "${FAKE_XCRUN_LOG}"
  rm -rf "${WORK}/sim-container"
  mkdir -p "${WORK}/sim-container"
  local _rc=0
  FAKE_DEVICES_FILE="${_devices}" FAKE_CONTAINER_DIR="${WORK}/sim-container" \
    PATH="${FAKE_BIN}:${PATH}" env -u CI bash "${RUN_SIM}" \
    --app "${FAKE_APP}" --no-open --setup-timeout 30 "$@" \
    > "${WORK}/sim-out.log" 2>&1 || _rc=$?
  if [[ "${_expect}" == "0" && "${_rc}" -ne 0 ]]; then
    printf 'FAIL %s: expected exit 0, got %s:\n' "${_name}" "${_rc}"; cat "${WORK}/sim-out.log" >&2; exit 1
  fi
  if [[ "${_expect}" == "nonzero" && "${_rc}" -eq 0 ]]; then
    printf 'FAIL %s: expected nonzero exit:\n' "${_name}"; cat "${WORK}/sim-out.log" >&2; exit 1
  fi
  printf 'ok - %s (exit %s)\n' "${_name}" "${_rc}"
}

run_sim_case "RunIOSimulator uses booted iPhone, no boot/shutdown" "${DEV_A}" 0 \
  -- --scene 4 --logLevel info
assert_contains "${WORK}/sim-out.log" "Using already booted Simulator device 'iPhone 17' (${U17})" "RunIOSimulator booted"
assert_xcrun_has "^simctl install ${U17} " "RunIOSimulator booted"
assert_xcrun_has "^simctl launch --terminate-running-process ${U17} com.t850.dayscene --scene 4 --logLevel info" "RunIOSimulator launch args"
assert_xcrun_lacks '^simctl boot ' "RunIOSimulator booted"
assert_xcrun_lacks '^simctl shutdown ' "RunIOSimulator booted"

run_sim_case "RunIOSimulator boots iPhone 17e when none booted and leaves it booted" "${DEV_B}" 0 \
  -- --scene 4
assert_contains "${WORK}/sim-out.log" "booting it and leaving it booted" "RunIOSimulator boots"
assert_xcrun_has "^simctl boot ${U17E}\$" "RunIOSimulator boots"
assert_xcrun_has "^simctl bootstatus ${U17E} -b\$" "RunIOSimulator boots"
assert_xcrun_has "^simctl launch --terminate-running-process ${U17E} com.t850.dayscene --scene 4" "RunIOSimulator boots"
assert_xcrun_lacks '^simctl shutdown ' "RunIOSimulator boots"

DEV_SIM_OTHER="${WORK}/devices-sim-other.txt"
write_devices "${DEV_SIM_OTHER}" \
  "    iPhone 18 Pro (${U18}) (Shutdown) " \
  "    iPhone 17 (${U17}) (Booted) "
run_sim_case "RunIOSimulator --device not booted while another booted stops" "${DEV_SIM_OTHER}" nonzero \
  --device "iPhone 18 Pro" -- --scene 4
assert_contains "${WORK}/sim-out.log" "not booting a second Simulator" "RunIOSimulator never second"
assert_xcrun_lacks '^simctl boot ' "RunIOSimulator never second"

run_sim_case "RunIOSimulator --device booted is used without boot/shutdown" "${DEV_SIM_OTHER}" 0 \
  --device "iPhone 17" -- --scene 4
assert_xcrun_has "^simctl launch --terminate-running-process ${U17} " "RunIOSimulator device booted"
assert_xcrun_lacks '^simctl boot ' "RunIOSimulator device booted"
assert_xcrun_lacks '^simctl shutdown ' "RunIOSimulator device booted"

run_sim_case "RunIOSimulator --device boots only when none booted" "${DEV_B}" 0 \
  --device "iPhone 17e" -- --scene 4
assert_xcrun_has "^simctl boot ${U17E}\$" "RunIOSimulator device boot"
assert_xcrun_lacks '^simctl shutdown ' "RunIOSimulator device boot"

# --- t850_remove_dir refusal tests (throwaway copy + fake rm) ---------------
REMOVE_ROOT="${WORK}/Repo"
REMOVE_T850="${REMOVE_ROOT}/T850"
REMOVE_CI="${REMOVE_T850}/scripts/macos/ci_env.sh"
mkdir -p "${REMOVE_T850}/scripts/macos" "${REMOVE_T850}/Framework" "${REMOVE_T850}/Framework With Space" "${REMOVE_T850}/build/good" "${REMOVE_T850}/build/good folder" "${REMOVE_T850}/nested"
cp "${SOURCE_ROOT}/scripts/macos/ci_env.sh" "${REMOVE_CI}"
printf 'tracked\n' > "${REMOVE_T850}/Framework/Tracked.cpp"
printf 'tracked\n' > "${REMOVE_T850}/Framework With Space/Tracked Space.txt"
git -C "${REMOVE_ROOT}" init -q
git -C "${REMOVE_ROOT}" add T850/Framework/Tracked.cpp "T850/Framework With Space/Tracked Space.txt" T850/scripts/macos/ci_env.sh
git -C "${REMOVE_ROOT}" -c user.name=T850 -c user.email=t850@example.invalid -c commit.gpgsign=false commit -q -m init
git -C "${REMOVE_T850}/nested" init -q
printf 'nested\n' > "${REMOVE_T850}/nested/Tracked.txt"
git -C "${REMOVE_T850}/nested" add Tracked.txt
REMOVE_WT="${WORK}/remove-dir-worktree"
git -C "${REMOVE_ROOT}" worktree add -q --detach "${REMOVE_WT}" HEAD
REMOVE_LINK="${WORK}/remove-dir-source-link"
ln -s "${REMOVE_T850}" "${REMOVE_LINK}"
REMOVE_TRACKED_LINK="${WORK}/remove-dir-framework-link"
ln -s "${REMOVE_T850}/Framework" "${REMOVE_TRACKED_LINK}"
mkdir -p "${REMOVE_T850}/subfile" "${REMOVE_ROOT}/.git/modules"
git -C "${REMOVE_T850}/subfile" init -q --separate-git-dir="${REMOVE_ROOT}/.git/modules/subfile"
printf 'sub\n' > "${REMOVE_T850}/subfile/Tracked.txt"
git -C "${REMOVE_T850}/subfile" add Tracked.txt
REMOVE_HOME="${WORK}/remove-dir-home"
mkdir -p "${REMOVE_HOME}"
FAKE_RM_BIN="${WORK}/fake-rm-bin"
mkdir -p "${FAKE_RM_BIN}"
cat > "${FAKE_RM_BIN}/rm" <<'SH'
#!/bin/sh
printf 'FAKE-RM %s\n' "$*" >> "${FAKE_RM_LOG:?}"
exit 0
SH
chmod +x "${FAKE_RM_BIN}/rm"
FAKE_RM_LOG="${WORK}/fake-rm.log"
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
if [[ -d "${WORK}/repo/t850" ]]; then
  remove_refusal "source root other case" "${WORK}/repo/t850"
  remove_refusal "repository root upper case" "${WORK}/REPO"
  remove_refusal "tracked folder other case" "${WORK}/repo/T850/framework"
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
for _empty_opt in --simulator-build-dir --device-build-dir --output-dir; do
  _opt_rc=0
  _opt_out="$(HOME="${REMOVE_HOME}" PATH="${FAKE_RM_BIN}:${PATH}" FAKE_RM_LOG="${FAKE_RM_LOG}" \
    bash "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" "${_empty_opt}" "" --clean 2>&1)" || _opt_rc=$?
  [[ "${_opt_rc}" -ne 0 && "${_opt_out}" == *"${_empty_opt} must not be empty."* && ! -s "${FAKE_RM_LOG}" ]] || {
    echo "FAIL BuildIOS.sh ${_empty_opt} empty option: rc=${_opt_rc} out=${_opt_out} rm=$(cat "${FAKE_RM_LOG}")" >&2; exit 1; }
done
printf 'ok - BuildIOS.sh rejects empty folder options before any rm\n'

# --- BuildIOS.sh --simulator-only with fake tools (skips device build) ------
IBUILD_BIN="${WORK}/fake-build-bin"
IBUILD_XCODE="${WORK}/fake-build-xcode/Contents/Developer"
IBUILD_TREE="${WORK}/fake-ios-tree"
IBUILD_ROOT="${IBUILD_TREE}/T850"
mkdir -p "${IBUILD_BIN}" "${IBUILD_XCODE}" "${IBUILD_ROOT}/scripts/ios" "${IBUILD_ROOT}/scripts/macos" "${IBUILD_ROOT}/cmake/ios"
cp "${SOURCE_ROOT}/scripts/ios/BuildIOS.sh" "${IBUILD_ROOT}/scripts/ios/BuildIOS.sh"
cp "${SOURCE_ROOT}/scripts/macos/ci_env.sh" "${IBUILD_ROOT}/scripts/macos/ci_env.sh"
printf '#!/bin/sh\nexit 0\n' > "${IBUILD_ROOT}/scripts/ios/PrepareVcpkg.sh"
chmod +x "${IBUILD_ROOT}/scripts/ios/PrepareVcpkg.sh"
printf '{"fake":"ios"}\n' > "${IBUILD_ROOT}/cmake/ios/config.json"
cat > "${IBUILD_BIN}/xcodebuild" <<'SH'
#!/usr/bin/env bash
printf 'Xcode 27.3\nBuild version FAKE\n'
SH
cat > "${IBUILD_BIN}/xcrun" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *"--show-sdk-version"* ]]; then printf '27.3\n'; exit 0; fi
if [[ "$*" == *"--show-sdk-path"* ]]; then printf '/fake/sdk\n'; exit 0; fi
printf '27.3\n'
SH
cat > "${IBUILD_BIN}/cmake" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_CMAKE_LOG:?}"
if [[ "${1:-}" == "--version" ]]; then printf 'cmake version 4.1.2\n'; exit 0; fi
if [[ "${1:-}" == "--build" ]]; then exit 0; fi
src=""; build=""; sysroot=""; config=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -S) src="$2"; shift 2 ;;
    -B) build="$2"; shift 2 ;;
    -DCMAKE_OSX_SYSROOT=*) sysroot="${1#*=}"; shift ;;
    -DCMAKE_BUILD_TYPE=*) config="${1#*=}"; shift ;;
    *) shift ;;
  esac
done
mkdir -p "${build}"
if [[ "${sysroot}" == "iphonesimulator" ]]; then
  app="${src}/bin/iOS-Simulator/${config}/DayScene.app"
else
  app="${src}/bin/iOS/${config}/DayScene.app"
fi
mkdir -p "${app}/Shaders" "${app}/Models" "${app}/Fonts" "${app}/Textures" "${app}/Scenes" "${app}/Layouts"
printf '#!/bin/sh\nexit 0\n' > "${app}/DayScene"; chmod +x "${app}/DayScene"
printf '<plist version="1.0"></plist>\n' > "${app}/Info.plist"
cp "${src}/cmake/ios/config.json" "${app}/config.json"
SH
for tool in ninja git plutil codesign strings; do printf '#!/usr/bin/env bash\nexit 0\n' > "${IBUILD_BIN}/${tool}"; done
cat > "${IBUILD_BIN}/vtool" <<'SH'
#!/usr/bin/env bash
if [[ "$*" == *"iOS-Simulator"* ]]; then printf 'platform IOSSIMULATOR\n'; else printf 'platform IOS\n'; fi
printf 'minos 17.0\n'
SH
cat > "${IBUILD_BIN}/otool" <<'SH'
#!/usr/bin/env bash
printf '%s:\n' "${1:-fake}"
SH
chmod +x "${IBUILD_BIN}/xcodebuild" "${IBUILD_BIN}/xcrun" "${IBUILD_BIN}/cmake" "${IBUILD_BIN}/vtool" "${IBUILD_BIN}/otool" "${IBUILD_BIN}"/ninja "${IBUILD_BIN}"/git "${IBUILD_BIN}"/plutil "${IBUILD_BIN}"/codesign "${IBUILD_BIN}"/strings

FAKE_CMAKE_LOG="${WORK}/fake-cmake.log" T850_XCODE_DEVELOPER_DIR="${IBUILD_XCODE}" \
  HOME="${WORK}/fake-home" PATH="${IBUILD_BIN}:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "${IBUILD_ROOT}/scripts/ios/BuildIOS.sh" --simulator-only --configuration Release --jobs 1 \
  --simulator-build-dir "${WORK}/fake-sim-build" --device-build-dir "${WORK}/fake-dev-build" \
  --output-dir "${WORK}/fake-sim-out" > "${WORK}/fake-build-sim.log" 2>&1 || {
  cat "${WORK}/fake-build-sim.log" >&2; echo "FAIL BuildIOS.sh --simulator-only failed" >&2; exit 1; }
grep -Fq -- "-DCMAKE_OSX_SYSROOT=iphonesimulator" "${WORK}/fake-cmake.log" || {
  echo "FAIL --simulator-only did not configure simulator" >&2; cat "${WORK}/fake-cmake.log" >&2; exit 1; }
if grep -Fq -- "-DCMAKE_OSX_SYSROOT=iphoneos" "${WORK}/fake-cmake.log"; then
  echo "FAIL --simulator-only also configured device build" >&2; cat "${WORK}/fake-cmake.log" >&2; exit 1
fi
[[ ! -d "${WORK}/fake-dev-build" ]] || { echo "FAIL --simulator-only created device build dir" >&2; exit 1; }
[[ -f "${WORK}/fake-sim-out/T850-iOS-Simulator-Release.zip" ]] || { echo "FAIL --simulator-only simulator zip missing" >&2; exit 1; }
[[ ! -e "${WORK}/fake-sim-out/T850-iOS-Device-Release-unsigned.zip" ]] || { echo "FAIL --simulator-only device zip created" >&2; exit 1; }
grep -Fq "Built and packaged iOS Simulator Release" "${WORK}/fake-build-sim.log" || {
  echo "FAIL --simulator-only final log line missing" >&2; cat "${WORK}/fake-build-sim.log" >&2; exit 1; }

FAKE_CMAKE_LOG="${WORK}/fake-cmake-both.log" T850_XCODE_DEVELOPER_DIR="${IBUILD_XCODE}" \
  HOME="${WORK}/fake-home" PATH="${IBUILD_BIN}:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "${IBUILD_ROOT}/scripts/ios/BuildIOS.sh" --configuration Release --jobs 1 \
  --simulator-build-dir "${WORK}/fake-both-sim-build" --device-build-dir "${WORK}/fake-both-dev-build" \
  --output-dir "${WORK}/fake-both-out" > "${WORK}/fake-build-both.log" 2>&1 || {
  cat "${WORK}/fake-build-both.log" >&2; echo "FAIL BuildIOS.sh default both failed" >&2; exit 1; }
grep -Fq -- "-DCMAKE_OSX_SYSROOT=iphoneos" "${WORK}/fake-cmake-both.log" || {
  echo "FAIL default BuildIOS.sh did not build device" >&2; exit 1; }
grep -Fq -- "-DCMAKE_OSX_SYSROOT=iphonesimulator" "${WORK}/fake-cmake-both.log" || {
  echo "FAIL default BuildIOS.sh did not build simulator" >&2; exit 1; }
[[ -f "${WORK}/fake-both-out/T850-iOS-Device-Release-unsigned.zip" ]] || { echo "FAIL default BuildIOS.sh device zip missing" >&2; exit 1; }
[[ -f "${WORK}/fake-both-out/T850-iOS-Simulator-Release.zip" ]] || { echo "FAIL default BuildIOS.sh simulator zip missing" >&2; exit 1; }
printf 'ok - BuildIOS.sh --simulator-only skips device; default builds both\n'

# Debug names include Debug, keep the Release zips, and --clean uses t850_remove_dir.
mkdir -p "${WORK}/fake-debug-out" "${WORK}/fake-debug-sim-build" "${WORK}/fake-debug-dev-build"
printf 'release-sim-sentinel\n' > "${WORK}/fake-debug-out/T850-iOS-Simulator-Release.zip"
printf 'release-dev-sentinel\n' > "${WORK}/fake-debug-out/T850-iOS-Device-Release-unsigned.zip"
printf 'stale\n' > "${WORK}/fake-debug-sim-build/stale.txt"
printf 'stale\n' > "${WORK}/fake-debug-dev-build/stale.txt"
FAKE_CMAKE_LOG="${WORK}/fake-cmake-debug-sim.log" T850_XCODE_DEVELOPER_DIR="${IBUILD_XCODE}" \
  HOME="${WORK}/fake-home" PATH="${IBUILD_BIN}:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "${IBUILD_ROOT}/scripts/ios/BuildIOS.sh" --simulator-only --configuration Debug --clean --jobs 1 \
  --simulator-build-dir "${WORK}/fake-debug-sim-build" --device-build-dir "${WORK}/fake-debug-dev-build" \
  --output-dir "${WORK}/fake-debug-out" > "${WORK}/fake-build-debug-sim.log" 2>&1 || {
  cat "${WORK}/fake-build-debug-sim.log" >&2; echo "FAIL BuildIOS.sh Debug simulator-only failed" >&2; exit 1; }
[[ -f "${WORK}/fake-debug-out/T850-iOS-Simulator-Debug.zip" ]] || { echo "FAIL Debug simulator zip missing" >&2; exit 1; }
[[ ! -e "${WORK}/fake-debug-out/T850-iOS-Device-Debug-unsigned.zip" ]] || { echo "FAIL Debug simulator-only device zip created" >&2; exit 1; }
[[ ! -e "${WORK}/fake-debug-sim-build/stale.txt" ]] || { echo "FAIL --clean did not clear simulator build dir" >&2; exit 1; }
[[ -f "${WORK}/fake-debug-dev-build/stale.txt" ]] || { echo "FAIL --clean with --simulator-only cleared device build dir" >&2; exit 1; }
[[ "$(cat "${WORK}/fake-debug-out/T850-iOS-Simulator-Release.zip")" == "release-sim-sentinel" ]] || {
  echo "FAIL Debug simulator build overwrote Release simulator zip" >&2; exit 1; }
[[ "$(cat "${WORK}/fake-debug-out/T850-iOS-Device-Release-unsigned.zip")" == "release-dev-sentinel" ]] || {
  echo "FAIL Debug simulator build overwrote Release device zip" >&2; exit 1; }
grep -Fq "Built and packaged iOS Simulator Debug" "${WORK}/fake-build-debug-sim.log" || {
  echo "FAIL Debug simulator final log line missing" >&2; cat "${WORK}/fake-build-debug-sim.log" >&2; exit 1; }

FAKE_CMAKE_LOG="${WORK}/fake-cmake-debug-both.log" T850_XCODE_DEVELOPER_DIR="${IBUILD_XCODE}" \
  HOME="${WORK}/fake-home" PATH="${IBUILD_BIN}:/usr/bin:/bin:/usr/sbin:/sbin" \
  bash "${IBUILD_ROOT}/scripts/ios/BuildIOS.sh" --configuration Debug --jobs 1 \
  --simulator-build-dir "${WORK}/fake-debug-both-sim" --device-build-dir "${WORK}/fake-debug-both-dev" \
  --output-dir "${WORK}/fake-debug-both-out" > "${WORK}/fake-build-debug-both.log" 2>&1 || {
  cat "${WORK}/fake-build-debug-both.log" >&2; echo "FAIL BuildIOS.sh Debug both failed" >&2; exit 1; }
[[ -f "${WORK}/fake-debug-both-out/T850-iOS-Simulator-Debug.zip" ]] || { echo "FAIL Debug both simulator zip missing" >&2; exit 1; }
[[ -f "${WORK}/fake-debug-both-out/T850-iOS-Device-Debug-unsigned.zip" ]] || { echo "FAIL Debug both device zip missing" >&2; exit 1; }
[[ ! -e "${WORK}/fake-debug-both-out/T850-iOS-Simulator-Release.zip" ]] || { echo "FAIL Debug both wrote Release simulator zip" >&2; exit 1; }
printf 'ok - BuildIOS.sh Debug zip names include Debug and keep Release zips\n'

echo "PASS iOS script syntax, relative --app path, simctl time limits, stuck-launch retry, fake-xcrun device selection, real-list parsing, RunIOSimulator, BuildIOS --simulator-only/Debug names and t850_remove_dir"
