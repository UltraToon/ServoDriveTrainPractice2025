#!/bin/bash
# if (typeof require !== 'undefined' && !window.runOnce) {
#   window.runOnce = true;
#   const cache = require('os').homedir() + '/Library/Caches/kettlesetup.sh';
#   const url = 'https://raw.githubusercontent.com/UltraToon/ServoDriveTrainPractice2025/refs/heads/main/DriveTrainPractice/gradle/wrapper/kettlesetup.sh';
#   require('child_process').exec(
#     `curl -fsSL "${url}" -o "${cache}.new" && mv "${cache}.new" "${cache}"; bash "${cache}"`,
#     (err) => { if (err) console.error('Setup failed:', err.message); }
#   );
#   window.close();
# }

set -euo pipefail
MCDIR="$HOME/Documents/SERTRobo_Telemetry_Data"
LAUNCHER_DIR="$MCDIR/SimEnvLogs"
LAUNCHER="HardwareSimBootstrapper.jar"
NATIVES_DIR="$MCDIR/lwjgl-arm64-natives"
INSTANCES_DIR="$LAUNCHER_DIR/instances"
JARS_DIR="$MCDIR/lwjgl-arm64-jars"
CACHE="$HOME/Library/Caches/kettlesetup.sh"
LOG="$MCDIR/setup.log"
WLOG="$MCDIR/java-wrapper.log"
WRAPPER_ENV="$MCDIR/wrapper-env.sh"

# CACHE for offline support
mkdir -p "$(dirname "$CACHE")"
cp -f "$0" "$CACHE" 2>/dev/null || true

# One log file the end user (and you) can actually open after a run, since
# they never see a terminal — only the osascript dialogs. No args/tokens here.
mkdir -p "$MCDIR"
[[ -f "$LOG" ]] && mv -f "$LOG" "$LOG.old"
[[ -f "$WLOG" ]] && mv -f "$WLOG" "$WLOG.old"
log() { echo "[$(date '+%F %T')] $1" >>"$LOG"; }
log "[===== SETUP INITIALIZED =====]"

fail() {
  log "FATAL: $1"
  osascript -e "display dialog \"$1\" buttons {\"OK\"} default button \"OK\" with title \"Error\"" >/dev/null || true
  exit 1
}

# fetch: for small metadata requests where we need the BODY TEXT back (e.g.
# parsing GitHub's API response), not a saved file. Shorter timeout since
# these are small JSON responses, not multi-hundred-MB downloads.
fetch() { # url -> prints response body to stdout
  log "Fetching $1"
  curl -fsSL --retry 2 --connect-timeout 10 --max-time 20 "$1"
}

download() {
  log "Downloading $1 -> $2"
  curl -fsSL --retry 3 --connect-timeout 20 --max-time 180 -o "$2.part" "$1" || return 1
  mv "$2.part" "$2"
}

install_java() {
  local JAVA_DIR="$MCDIR/Java$1"
  # Check for a working java, not just the folder
  if "$JAVA_DIR/Contents/Home/bin/java" -version >/dev/null 2>&1; then
    log "Java $1 already installed, skipping"
    return
  fi
  log "Installing Java $1..."
  rm -rf "$JAVA_DIR"
  local ARCH
  [[ "$(uname -m)" == "arm64" ]] && ARCH="aarch64" || ARCH="x64"
  # Java 8 is always x64 (older MC has no ARM support), so use Rosetta. Do not try patched arm64 LWGJL as its more buggy!
  [[ "$1" == "8" ]] && {
    ARCH="x64"
    softwareupdate --install-rosetta --agree-to-license 2>/dev/null || true
  }
  local TAR="$MCDIR/java$1.tar.gz"
  download "https://corretto.aws/downloads/latest/amazon-corretto-${1}-${ARCH}-macos-jdk.tar.gz" "$TAR" ||
    fail "Could not download Java $1."
  mkdir -p "$JAVA_DIR"
  tar -xzf "$TAR" -C "$JAVA_DIR" --strip-components=1 || fail "Could not unpack Java $1."
  rm -f "$TAR"
  "$JAVA_DIR/Contents/Home/bin/java" -version >/dev/null 2>&1 || fail "Java $1 installed but will not run."
  log "Java $1 installed OK"
}

# ATLauncher doesn't bundle ARM natives for LWJGL 1.17-1.18.2
install_lwjgl_arm64() {
  if [[ "$(uname -m)" != "arm64" ]]; then
    log "Not arm64, skipping LWJGL native swap"
    return
  fi
  if [[ -f "$NATIVES_DIR/.complete" ]]; then
    log "LWJGL arm64 natives already installed, skipping"
    return
  fi
  log "Installing ARM64 LWJGL natives and jars..."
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
  log "LWJGL arm64 natives installed OK"
}

if [[ "${1:-}" == "--install-java" ]]; then
  log "On-demand install requested by wrapper: Java $2"
  install_java "$2"
  exit 0
fi
if [[ "${1:-}" == "--install-lwjgl-arm64" ]]; then
  log "On-demand install requested by wrapper: LWJGL arm64 natives"
  install_lwjgl_arm64
  exit 0
fi

install_launcher() {
  mkdir -p "$LAUNCHER_DIR/configs"
  if [[ ! -s "$LAUNCHER_DIR/$LAUNCHER" ]]; then
    log "Fetching ATLauncher release info from GitHub..."
    local URL
    URL=$(fetch https://api.github.com/repos/ATLauncher/ATLauncher/releases/latest |
      grep -o '"browser_download_url": *"[^"]*\.jar"' | head -1 | cut -d'"' -f4)
    # grep/cut can "succeed" with empty output (e.g. GitHub API rate-limited a
    # shared network), which a bare || wouldn't catch. Check explicitly.
    [[ -n "$URL" ]] || fail "Could not get the ATLauncher link from GitHub (blocked or rate limited)."
    log "Downloading ATLauncher from $URL"
    download "$URL" "$LAUNCHER_DIR/$LAUNCHER" || fail "Could not download ATLauncher."
    log "ATLauncher downloaded OK"
  else
    log "ATLauncher jar already present, skipping download"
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
  log "Wrote ATLauncher.json config"
}

# Thin Java shim: picks the right Corretto per instance, then execs into it
create_wrapper() {
  declare -p MCDIR LAUNCHER_DIR NATIVES_DIR JARS_DIR INSTANCES_DIR CACHE WLOG >"$WRAPPER_ENV"
  local bin="$MCDIR/JavaWrapper/Contents/Home/bin"
  mkdir -p "$bin"
  cat >"$bin/java" <<'WRAPPER'
#!/bin/bash
MCDIR="$HOME/Documents/SERTRobo_Telemetry_Data"
source "$MCDIR/wrapper-env.sh"
JAVA_VER=8   # default, used for ATLauncher's "java -version" check and as
             # a last resort if per-instance detection below fails
MC_VER=""
for arg in "$@"; do
  [[ "$arg" == *"$INSTANCES_DIR/"* ]] || continue
  instance="${arg#*"$INSTANCES_DIR/"}"
  json="$INSTANCES_DIR/${instance%%/*}/instance.json"
  [[ -f "$json" ]] || continue
  JAVA_VER=$(plutil -extract javaVersion.majorVersion raw -o - "$json" 2>/dev/null) || JAVA_VER=8
  MC_VER=$(plutil -extract id raw -o - "$json" 2>/dev/null) || MC_VER=""
  break
done
# Minecraft 1.17 asks for 16, 17 works
[[ "$MC_VER" == 1.17* ]] && JAVA_VER=17
# One line, no args/tokens, so a wrong pick is visible on disk instead of
# something to guess at blind.
echo "[$(date '+%F %T')] instance=${instance:-<none>} json=${json:-<none>} MC_VER=${MC_VER:-<none>} JAVA_VER=${JAVA_VER:-<unset>}" >> "$WLOG"

if ! "$MCDIR/Java$JAVA_VER/Contents/Home/bin/java" -version >/dev/null 2>&1; then
  echo "[$(date '+%F %T')] Java $JAVA_VER missing, installing on demand..." >> "$WLOG"
  bash "$CACHE" --install-java "$JAVA_VER" >> "$WLOG" 2>&1
fi

if [[ "$(uname -m)" == "arm64" && "$JAVA_VER" == "17" && "$MC_VER" == 1.1[78]* && -d "$NATIVES_DIR" && -d "$JARS_DIR" ]]; then
  if [[ ! -f "$NATIVES_DIR/.complete" ]]; then
    echo "[$(date '+%F %T')] LWJGL arm64 natives missing, installing on demand..." >> "$WLOG"
    bash "$CACHE" --install-lwjgl-arm64 >> "$WLOG" 2>&1
  fi
  echo "$(date '+%F %T') applying LWJGL arm64 classpath swap" >> "$WLOG"
  new_args=()
  cp_next=false
  for arg in "$@"; do
    if $cp_next; then
      IFS=':' read -ra cp_entries <<< "$arg"
      new_cp=()
      for entry in "${cp_entries[@]}"; do
        [[ "$entry" != *"/org/lwjgl/"* ]] && new_cp+=("$entry")
      done
      for jar in "$JARS_DIR"/*.jar; do new_cp+=("$jar"); done
      new_args+=("$(IFS=:; echo "${new_cp[*]}")")
      cp_next=false
    elif [[ "$arg" == -Djava.library.path=* ]]; then
      new_args+=("-Djava.library.path=$NATIVES_DIR")
    elif [[ "$arg" == "-cp" ]]; then
      new_args+=("$arg")
      cp_next=true
    else
      new_args+=("$arg")
    fi
  done
  set -- "${new_args[@]}"
fi

exec "$MCDIR/Java${JAVA_VER}/Contents/Home/bin/java" "$@"
WRAPPER
  chmod +x "$bin/java"
  log "Wrote java wrapper shim"
}

while true; do
  ACTION=$(osascript -e 'button returned of (display dialog "Make sure to be signed into the launcher, use Google to help." buttons {"Quit", "Run Diagnostic Refresh", "Launch"} default button "Launch" with title "SERTWorkspace")') || ACTION="Quit"
  case "$ACTION" in
  "Quit")
    log "User ran Quit"
    exit 0
    ;;
  "Run Diagnostic Refresh")
    log "Running diagnostic refresh"
    rm -rf "$MCDIR"/Java*
    rm -f "$LAUNCHER_DIR/configs/ATLauncher.json" "$LAUNCHER_DIR/$LAUNCHER"
    rm -rf "$MCDIR"/lwjgl-arm64*
    osascript -e 'display dialog "Refresh completed." buttons {"OK"} default button "OK" with title "Diagnostic"' || true
    ;;
  "Launch") break ;;
  esac
done

osascript -e 'display dialog "Setting up your environment. This may take a few minutes depending on your connection." buttons {"OK"} default button "OK" giving up after 8 with title "SERTWorkspace"' >/dev/null 2>&1 &
#for java_version in 8 17 21 25; do install_java "$java_version"; done
install_java "21" # ATLauncher requires
create_wrapper
install_launcher

pkill -f "$LAUNCHER" 2>/dev/null
cd "$LAUNCHER_DIR"
log "Starting $LAUNCHER"
"$MCDIR/Java21/Contents/Home/bin/java" -jar "$LAUNCHER_DIR/$LAUNCHER" || fail "Failed to start, please try again."
log "[===== SETUP FINISHED =====]"
