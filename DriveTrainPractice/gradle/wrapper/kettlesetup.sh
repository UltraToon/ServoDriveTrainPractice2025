#!/bin/bash
set -euo pipefail
REMOTE_URL="https://raw.githubusercontent.com/UltraToon/ServoDriveTrainPractice2025/refs/heads/main/DriveTrainPractice/gradle/wrapper/kettlesetup.sh"
MCDIR="$HOME/Documents/SERTRobo_Telemetry_Data"
LAUNCHER_DIR="$MCDIR/SimEnvLogs"
LAUNCHER="HardwareSimBootstrapper.jar"
NATIVES_DIR="$MCDIR/lwjgl-arm64-natives"
JARS_DIR="$MCDIR/lwjgl-arm64-jars"

fail() {
  echo "ERROR: $1" >&2
  osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"Error\"" >/dev/null || true
  exit 1
}

download() { # url destination
  curl -fL --retry 3 --connect-timeout 20 --progress-bar -o "$2.part" "$1" || return 1
  mv "$2.part" "$2"
}

# Self-update: pull the latest copy of THIS script from GitHub and, if it's
# different and valid, overwrite ourselves and restart. SERT_SKIP_UPDATE
# guards against checking twice in one run after the restart. Runs best-effort:
# any failure (offline, blocked, bad response) just falls through to running
# whatever is already on disk, so this never blocks a friend who has no internet.
self_update() {
  [[ -n "${SERT_SKIP_UPDATE:-}" ]] && return
  [[ -f "$0" ]] || return
  local tmp
  tmp="$(mktemp)"
  if curl -fsSL --connect-timeout 8 -o "$tmp" "$REMOTE_URL" 2>/dev/null \
      && head -1 "$tmp" | grep -q '^#!/bin/bash' \
      && bash -n "$tmp" 2>/dev/null \
      && ! cmp -s "$tmp" "$0"; then
    cp "$tmp" "$0"
    chmod +x "$0"
    rm -f "$tmp"
    exec env SERT_SKIP_UPDATE=1 "$0" "$@"
  fi
  rm -f "$tmp"
}

install_java() {
  local JAVA_DIR="$MCDIR/Java$1"
  # Check for a working java, not just the folder
  "$JAVA_DIR/Contents/Home/bin/java" -version >/dev/null 2>&1 && return
  rm -rf "$JAVA_DIR"
  local ARCH
  [[ "$(uname -m)" == "arm64" ]] && ARCH="aarch64" || ARCH="x64"
  # Java 8 is always x64 (older MC has no ARM support), so ARM Macs need Rosetta.
  # Always attempted, failure ignored: this command reliably returns nonzero
  # in cases that are actually fine (already installed, non-interactive shell).
  [[ "$1" == "8" ]] && {
    ARCH="x64"
    softwareupdate --install-rosetta --agree-to-license 2>/dev/null || true
  }
  # Closes itself, so there is nothing to kill
  osascript -e "display dialog \"Installing Java $1. This can take a few minutes.\" buttons {\"OK\"} default button \"OK\" giving up after 8 with title \"Java Installer\"" >/dev/null 2>&1 &
  mkdir -p "$MCDIR"
  local TAR="$MCDIR/java$1.tar.gz"
  download "https://corretto.aws/downloads/latest/amazon-corretto-${1}-${ARCH}-macos-jdk.tar.gz" "$TAR" ||
    fail "Could not download Java $1."
  mkdir -p "$JAVA_DIR"
  tar -xzf "$TAR" -C "$JAVA_DIR" --strip-components=1 || fail "Could not unpack Java $1."
  rm -f "$TAR"
  "$JAVA_DIR/Contents/Home/bin/java" -version >/dev/null 2>&1 || fail "Java $1 installed but will not run."
}

# ATLauncher doesn't bundle ARM natives for LWJGL 1.17-1.18.2
install_lwjgl_arm64() {
  [[ "$(uname -m)" != "arm64" || -f "$NATIVES_DIR/.complete" ]] && return
  echo "Installing ARM64 LWJGL natives and jars..."
  rm -rf "$NATIVES_DIR" "$JARS_DIR"
  mkdir -p "$NATIVES_DIR" "$JARS_DIR"
  local BASE="https://repo1.maven.org/maven2/org/lwjgl"
  local VER="3.3.1"
  for module in lwjgl lwjgl-glfw lwjgl-openal lwjgl-opengl lwjgl-stb lwjgl-jemalloc lwjgl-tinyfd; do
    download "${BASE}/${module}/${VER}/${module}-${VER}.jar" "$JARS_DIR/${module}-${VER}.jar" ||
      fail "Could not download $module."
    download "${BASE}/${module}/${VER}/${module}-${VER}-natives-macos-arm64.jar" "$MCDIR/native.jar" ||
      fail "Could not download $module natives."
    unzip -q -o -j "$MCDIR/native.jar" "*.dylib" -d "$NATIVES_DIR"
    rm -f "$MCDIR/native.jar"
  done
  touch "$NATIVES_DIR/.complete"
}

install_launcher() {
  mkdir -p "$LAUNCHER_DIR/configs"
  if [[ ! -s "$LAUNCHER_DIR/$LAUNCHER" ]]; then
    local URL
    URL=$(curl -fsSL https://api.github.com/repos/ATLauncher/ATLauncher/releases/latest |
      grep -o '"browser_download_url": *"[^"]*\.jar"' | head -1 | cut -d'"' -f4) ||
      fail "Could not get the ATLauncher link from GitHub (blocked or rate limited)."
    download "$URL" "$LAUNCHER_DIR/$LAUNCHER" || fail "Could not download ATLauncher."
  fi
  [[ -f "$LAUNCHER_DIR/configs/ATLauncher.json" ]] && return
  cat >"$LAUNCHER_DIR/configs/ATLauncher.json" <<SETTINGS
{
  "firstTimeRun": false,
  "selectedTabOnStartup": 3,
  "useJavaProvidedByMinecraft": false,
  "usingCustomJavaPath": true,
  "ignoreJavaOnInstanceLaunch": true,
  "javaPath": "${MCDIR}/JavaWrapper/Contents/Home",
  "keepLauncherOpen": true,
  "enableConsole": false,
  "useRecycleBin": true,
  "maximumMemory": 4096,
  "enableAnalytics": false,
  "enableAutomaticBackupAfterLaunch": true,
  "backupMode": "NORMAL",
  "defaultInstanceSorting": "BY_LAST_PLAYED",
  "theme": "com.atlauncher.themes.OneDark"
}
SETTINGS
}

# Thin Java shim: picks the right Corretto per instance, then execs into it
create_wrapper() {
  local bin="$MCDIR/JavaWrapper/Contents/Home/bin"
  mkdir -p "$bin"
  cat >"$bin/java" <<'WRAPPER'
#!/bin/bash
MCDIR="$HOME/Documents/SERTRobo_Telemetry_Data"
INSTANCES="$MCDIR/SimEnvLogs/instances"
NATIVES="$MCDIR/lwjgl-arm64-natives"
JARS="$MCDIR/lwjgl-arm64-jars"
JAVA_VER=21   # default, used for ATLauncher's "java -version" check
MC_VER=""
for arg in "$@"; do
  [[ "$arg" == *"$INSTANCES/"* ]] || continue
  instance="${arg#*"$INSTANCES/"}"
  json="$INSTANCES/${instance%%/*}/instance.json"
  [[ -f "$json" ]] || continue
  JAVA_VER=$(plutil -extract javaVersion.majorVersion raw -o - "$json" 2>/dev/null) || JAVA_VER=8
  MC_VER=$(plutil -extract id raw -o - "$json" 2>/dev/null) || MC_VER=""
  break
done
# Minecraft 1.17 asks for 16, 17 works
[[ "$MC_VER" == 1.17* ]] && JAVA_VER=17

if [[ "$(uname -m)" == "arm64" && "$JAVA_VER" == "17" && "$MC_VER" == 1.1[78]* && -d "$NATIVES" && -d "$JARS" ]]; then
  new_args=()
  cp_next=false
  for arg in "$@"; do
    if $cp_next; then
      IFS=':' read -ra cp_entries <<< "$arg"
      new_cp=()
      for entry in "${cp_entries[@]}"; do
        [[ "$entry" != *"/org/lwjgl/"* ]] && new_cp+=("$entry")
      done
      for jar in "$JARS"/*.jar; do new_cp+=("$jar"); done
      new_args+=("$(IFS=:; echo "${new_cp[*]}")")
      cp_next=false
    elif [[ "$arg" == -Djava.library.path=* ]]; then
      new_args+=("-Djava.library.path=$NATIVES")
    elif [[ "$arg" == "-cp" ]]; then
      new_args+=("$arg")
      cp_next=true
    else
      new_args+=("$arg")
    fi
  done
  set -- "${new_args[@]}"
fi

# No logging here: extra output can break version checks, and args contain your login token
exec "$MCDIR/Java${JAVA_VER}/Contents/Home/bin/java" "$@"
WRAPPER
  chmod +x "$bin/java"
}

self_update "$@"

while true; do
  ACTION=$(osascript -e 'button returned of (display dialog "Make sure to be signed into the launcher, use Google to help." buttons {"Quit", "Run Diagnostic", "Launch"} default button "Launch" with title "SERTWorkspace")')
  case "$ACTION" in
  "Quit")
    exit 0
    ;;
  "Run Diagnostic")
    rm -rf "$MCDIR"/Java*
    rm -f "$LAUNCHER_DIR/configs/ATLauncher.json" "$LAUNCHER_DIR/$LAUNCHER"
    rm -rf "$MCDIR"/lwjgl-arm64*
    osascript -e 'display dialog "Diagnostic Completed." buttons {"OK"} default button "OK" with title "Diagnostic"'
    ;;
  "Launch") break ;;
  esac
done

for java_version in 8 17 21 25; do install_java "$java_version"; done
install_lwjgl_arm64
create_wrapper
install_launcher

pkill -f "$LAUNCHER" 2>/dev/null || true
cd "$LAUNCHER_DIR"
"$MCDIR/Java21/Contents/Home/bin/java" -jar "$LAUNCHER_DIR/$LAUNCHER" || fail "Failed to start, please try again."
