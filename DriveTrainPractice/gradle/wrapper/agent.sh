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
#
# Single-instance: a live run holds run/kettlesetup.lock (mkdir is atomic, no
# flock needed). A second run offers "Quit" or "Kill & Continue"; stale locks
# are reclaimed only when the PID is dead AND is not a kettlesetup process.
# The wrapper's --install-* sub-invocations deliberately bypass the lock.

set -euo pipefail
MCDIR="$HOME/Documents/SERTRobo_Telemetry_Data"
LAUNCHER_DIR="$MCDIR/SimEnvLogs"
LAUNCHER="HardwareSimBootstrapper.jar"
NATIVES_DIR="$MCDIR/lwjgl-arm64-natives"
INSTANCES_DIR="$LAUNCHER_DIR/instances"
JARS_DIR="$MCDIR/lwjgl-arm64-jars"
LWJGL_VER="3.3.1"
CACHE="$HOME/Library/Caches/kettlesetup.sh"
LOGDIR="$MCDIR/logs"
LOG="$LOGDIR/setup.log"
WLOG="$LOGDIR/java-wrapper.log"
WRAPPER_ENV="$MCDIR/wrapper-env.sh"
RUNDIR="$MCDIR/run"
LOCKDIR="$RUNDIR/kettlesetup.lock"
PIDFILE="$LOCKDIR/pid"
LOG_CAP=$((5 * 1024 * 1024)) # rotate above 5 MB, keep one .1

# Logs live in their own folder and are appended, never truncated per run, so
# a failed launch can still be inspected afterwards.
mkdir -p "$LOGDIR" "$RUNDIR" "$(dirname "$CACHE")"

# One-time migration from the old $MCDIR/*.log layout so the last run survives
# the upgrade.
if [[ -f "$MCDIR/setup.log" && ! -f "$LOG" ]]; then mv -f "$MCDIR/setup.log" "$LOG" 2>/dev/null || true; fi
if [[ -f "$MCDIR/java-wrapper.log" && ! -f "$WLOG" ]]; then mv -f "$MCDIR/java-wrapper.log" "$WLOG" 2>/dev/null || true; fi

log() { echo "[$(date '+%F %T')] $1" >>"$LOG"; }

cap_log() {
  local f="$1" sz
  [[ -f "$f" ]] || return 0
  sz=$(stat -f%z "$f" 2>/dev/null || echo 0)
  if [[ "$sz" -gt "$LOG_CAP" ]]; then
    mv -f "$f" "$f.1"
    log "Rotated $(basename "$f") (was $sz bytes)"
  fi
}

# Offline copy used by the wrapper's on-demand installers. Skip when we ARE
# the cached copy; write atomically so a killed run can't leave a half file.
if [[ "$0" != "$CACHE" ]]; then
  cp -f "$0" "$CACHE.tmp" 2>/dev/null && mv -f "$CACHE.tmp" "$CACHE" 2>/dev/null || true
fi

fail() {
  log "FATAL: $1"
  local msg=${1//\\/\\\\}
  msg=${msg//\"/\\\"}
  osascript -e "display dialog \"$msg\" buttons {\"OK\"} default button \"OK\" with title \"Error\"" >/dev/null || true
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
  curl -fsSL --retry 3 --retry-all-errors --connect-timeout 20 -o "$2.part" "$1" || return 1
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
  if [[ "$(uname -m)" == "arm64" ]]; then ARCH="aarch64"; else ARCH="x64"; fi
  # Java 8 is always x64 (older MC has no ARM support), so use Rosetta. Do not try patched arm64 LWGJL as its more buggy!
  if [[ "$1" == "8" ]]; then
    ARCH="x64"
    softwareupdate --install-rosetta --agree-to-license 2>/dev/null || true
  fi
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
  local VER="$LWJGL_VER"
  # 3.3.1 is pinned on purpose: its bundled GLFW predates the macOS
  # glfwSetWindowIcon -> GLFW_FEATURE_UNAVAILABLE (65548) behaviour.
  if [[ -f "$NATIVES_DIR/.complete" ]] && [[ "$(cat "$NATIVES_DIR/.complete" 2>/dev/null || true)" == "$VER" ]]; then
    log "LWJGL $VER arm64 natives already installed, skipping"
    return
  fi
  log "Installing ARM64 LWJGL $VER natives and jars..."
  rm -rf "$NATIVES_DIR" "$JARS_DIR"
  mkdir -p "$NATIVES_DIR" "$JARS_DIR"
  local BASE="https://repo1.maven.org/maven2/org/lwjgl"
  local module
  for module in lwjgl lwjgl-glfw lwjgl-openal lwjgl-opengl lwjgl-stb lwjgl-jemalloc lwjgl-tinyfd; do
    download "${BASE}/${module}/${VER}/${module}-${VER}.jar" "$JARS_DIR/${module}-${VER}.jar" ||
      fail "Could not download $module."
    download "${BASE}/${module}/${VER}/${module}-${VER}-natives-macos-arm64.jar" "$MCDIR/native.jar" ||
      fail "Could not download $module natives."
    unzip -q -o -j "$MCDIR/native.jar" "*.dylib" -d "$NATIVES_DIR" ||
      log "WARNING: $module natives jar had no .dylib"
    rm -f "$MCDIR/native.jar"
  done
  [[ -f "$NATIVES_DIR/liblwjgl.dylib" ]] || fail "LWJGL natives are incomplete (liblwjgl.dylib missing)."
  echo "$VER" >"$NATIVES_DIR/.complete"
  log "LWJGL $VER arm64 natives installed OK (arch: $(lipo -archs "$NATIVES_DIR/liblwjgl.dylib" 2>/dev/null || echo unknown))"
}

# The wrapper calls these while the main run holds the lock, so they must
# return before acquire_lock() below.
case "${1:-}" in
--install-java)
  [[ -n "${2:-}" ]] || fail "install-java called without a version"
  log "===== CHILD START --install-java $2 pid=$$ ====="
  install_java "$2"
  log "===== CHILD END --install-java $2 pid=$$ ====="
  exit 0
  ;;
--install-lwjgl-arm64)
  log "===== CHILD START --install-lwjgl-arm64 pid=$$ ====="
  install_lwjgl_arm64
  log "===== CHILD END --install-lwjgl-arm64 pid=$$ ====="
  exit 0
  ;;
esac

# A PID alone is not enough (PIDs get reused), so also match the command.
lock_is_ours() {
  local pid="$1" cmd
  [[ -n "$pid" ]] || return 1
  [[ "$pid" != "$$" ]] || return 0
  kill -0 "$pid" 2>/dev/null || return 1
  # Alive. Only answer "not ours" when ps positively identifies a different
  # process (PID reuse). If ps is missing or prints nothing we keep "ours": a
  # false live lock just prompts, while a false stale lock steals a running
  # session (which is what used to happen).
  cmd=$(ps -p "$pid" -o command= 2>/dev/null || true)
  if [[ -n "$cmd" ]] && [[ "$cmd" != *kettlesetup* ]]; then
    return 1
  fi
  return 0
}

release_lock() {
  if [[ -f "$PIDFILE" ]] && [[ "$(cat "$PIDFILE" 2>/dev/null || true)" == "$$" ]]; then
    rm -rf "$LOCKDIR"
  fi
}

acquire_lock() {
  local pid choice i
  while :; do
    if mkdir "$LOCKDIR" 2>/dev/null; then
      echo $$ >"$PIDFILE"
      trap 'log "===== SESSION END pid=$$ exit=$? ====="; release_lock' EXIT
      trap 'release_lock; exit 130' INT TERM
      return 0
    fi

    pid=$(cat "$PIDFILE" 2>/dev/null || true)
    # The winner may have mkdir'd but not written its PID yet.
    i=0
    while [[ -z "$pid" && "$i" -lt 5 ]]; do
      sleep 0.1
      pid=$(cat "$PIDFILE" 2>/dev/null || true)
      i=$((i + 1))
    done

    if lock_is_ours "$pid"; then
      choice="Quit"
      choice=$(osascript -e "button returned of (display dialog \"kettlesetup is already running (PID $pid).\\n\\nKill it and continue?\" buttons {\"Quit\", \"Kill & Continue\"} default button \"Quit\" with icon caution with title \"SERTWorkspace\")" 2>/dev/null) || choice="Quit"
      if [[ "$choice" != "Kill & Continue" ]]; then
        log "Another instance (pid=$pid) is running; user chose Quit"
        exit 0
      fi
      log "User chose to kill the running instance pid=$pid"
      kill "$pid" 2>/dev/null || true
      i=0
      while kill -0 "$pid" 2>/dev/null && [[ "$i" -lt 25 ]]; do
        sleep 0.2
        i=$((i + 1))
      done
      kill -9 "$pid" 2>/dev/null || true
      # The launcher's Java child outlives the shell, so clear it as well.
      pkill -f "java .*$LAUNCHER" 2>/dev/null || true
      rm -rf "$LOCKDIR"
      continue
    fi

    log "Removing stale lock (pid=${pid:-<none>})"
    rm -rf "$LOCKDIR"
  done
}

acquire_lock
cap_log "$LOG"
cap_log "$WLOG"
log "===== SESSION START pid=$$ ====="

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
  local cfg="$LAUNCHER_DIR/configs/ATLauncher.json"
  if [[ -f "$cfg" ]]; then
    # ATLauncher rewrites its settings after a crash and can drop the custom
    # (shim) Java path, falling back to an auto-detected JDK. Re-assert just
    # those keys and leave the user's other settings alone.
    if plutil -replace javaPath -string "$MCDIR/JavaWrapper/Contents/Home" "$cfg" 2>/dev/null; then
      plutil -replace usingCustomJavaPath -bool true "$cfg" 2>/dev/null || true
      plutil -replace useJavaProvidedByMinecraft -bool false "$cfg" 2>/dev/null || true
      plutil -replace ignoreJavaOnInstanceLaunch -bool true "$cfg" 2>/dev/null || true
      log "Re-asserted custom javaPath in ATLauncher.json"
      return
    fi
    log "Could not patch ATLauncher.json; rewriting it with defaults"
  fi
  cat >"$cfg" <<SETTINGS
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
  declare -p MCDIR LAUNCHER_DIR NATIVES_DIR JARS_DIR LWJGL_VER INSTANCES_DIR CACHE WLOG >"$WRAPPER_ENV"
  local bin="$MCDIR/JavaWrapper/Contents/Home/bin"
  mkdir -p "$bin"
  cat >"$bin/java" <<'WRAPPER'
#!/bin/bash
MCDIR="$HOME/Documents/SERTRobo_Telemetry_Data"
WLOG="$MCDIR/logs/java-wrapper.log"
mkdir -p "$(dirname "$WLOG")"
if [[ -f "$MCDIR/wrapper-env.sh" ]]; then source "$MCDIR/wrapper-env.sh"; fi

JAVA_VER=8   # default, used for ATLauncher's "java -version" check and as
             # a last resort if per-instance detection below fails
MC_VER=""
instance=""
json=""
JLP=""
for arg in "$@"; do
  if [[ "$arg" == -Djava.library.path=* ]]; then JLP="${arg#*=}"; fi
  [[ "$arg" == *"$INSTANCES_DIR/"* ]] || continue
  instance="${arg#*"$INSTANCES_DIR/"}"
  json="$INSTANCES_DIR/${instance%%/*}/instance.json"
  [[ -f "$json" ]] || continue
  JAVA_VER=$(plutil -extract javaVersion.majorVersion raw -o - "$json" 2>/dev/null || true)
  # "id" is what the old shim used successfully; keep it first, then fall
  # back to the other keys ATLauncher/Forge-style instances use.
  MC_VER=$(plutil -extract id raw -o - "$json" 2>/dev/null || true)
  [[ -n "$MC_VER" ]] || MC_VER=$(plutil -extract version raw -o - "$json" 2>/dev/null || true)
  [[ -n "$MC_VER" ]] || MC_VER=$(plutil -extract minecraftVersion raw -o - "$json" 2>/dev/null || true)
  [[ -n "$JAVA_VER" ]] || JAVA_VER=8
  break
done
[[ -n "$JAVA_VER" ]] || JAVA_VER=8
# Minecraft 1.17 asks for 16, 17 works
[[ "$MC_VER" == 1.17* ]] && JAVA_VER=17
# One line, no args/tokens, so a wrong pick is visible on disk instead of
# something to guess at blind.
echo "[$(date '+%F %T')] instance=${instance:-<none>} json=${json:-<none>} MC_VER=${MC_VER:-<none>} JAVA_VER=${JAVA_VER:-<unset>} java.library.path=${JLP:-<none>}" >>"$WLOG"

if ! "$MCDIR/Java$JAVA_VER/Contents/Home/bin/java" -version >/dev/null 2>&1; then
  echo "[$(date '+%F %T')] Java $JAVA_VER missing, installing on demand..." >>"$WLOG"
  if ! bash "$CACHE" --install-java "$JAVA_VER" >>"$WLOG" 2>&1; then
    echo "[$(date '+%F %T')] FATAL: Java $JAVA_VER install failed" >>"$WLOG"
    exit 1
  fi
fi

# 1.19+ ships its own ARM natives; only 1.17-1.18.2 need this swap. Java 8 is
# x86_64 (Rosetta) and must never load arm64 dylibs.
if [[ "$(uname -m)" == "arm64" && "$MC_VER" == 1.1[78]* && "$JAVA_VER" != "8" ]]; then
  # Install *before* checking for the dirs: Diagnostic Refresh wipes them, so
  # requiring them here would silently skip both the install and the swap.
  if [[ ! -f "$NATIVES_DIR/liblwjgl.dylib" ]] || [[ "$(cat "$NATIVES_DIR/.complete" 2>/dev/null || true)" != "${LWJGL_VER:-3.3.1}" ]]; then
    echo "[$(date '+%F %T')] LWJGL arm64 natives missing/stale, installing on demand..." >>"$WLOG"
    if ! bash "$CACHE" --install-lwjgl-arm64 >>"$WLOG" 2>&1; then
      echo "[$(date '+%F %T')] FATAL: LWJGL arm64 install failed" >>"$WLOG"
      exit 1
    fi
  fi
  if [[ ! -f "$NATIVES_DIR/liblwjgl.dylib" ]]; then
    echo "[$(date '+%F %T')] FATAL: LWJGL arm64 natives still missing after install" >>"$WLOG"
    exit 1
  fi
  echo "[$(date '+%F %T')] applying LWJGL arm64 classpath swap" >>"$WLOG"
  new_args=()
  cp_next=false
  saw_jlp=false
  for arg in "$@"; do
    if $cp_next; then
      IFS=':' read -ra cp_entries <<<"$arg"
      new_cp=()
      for entry in "${cp_entries[@]}"; do
        [[ "$entry" != *"/org/lwjgl/"* ]] && new_cp+=("$entry")
      done
      for jar in "$JARS_DIR"/*.jar; do
        [[ -e "$jar" ]] && new_cp+=("$jar")
      done
      new_args+=("$(IFS=:; echo "${new_cp[*]}")")
      cp_next=false
    elif [[ "$arg" == -Djava.library.path=* ]]; then
      new_args+=("-Djava.library.path=$NATIVES_DIR")
      saw_jlp=true
    elif [[ "$arg" == -Dorg.lwjgl.librarypath=* ]]; then
      new_args+=("-Dorg.lwjgl.librarypath=$NATIVES_DIR")
    elif [[ "$arg" == "-cp" ]]; then
      new_args+=("$arg")
      cp_next=true
    else
      new_args+=("$arg")
    fi
  done
  set -- "${new_args[@]}"
  # Some launchers omit java.library.path; JVM options must precede the main
  # class, so prepend instead of append.
  if ! $saw_jlp; then
    set -- "-Djava.library.path=$NATIVES_DIR" "$@"
  fi
  echo "[$(date '+%F %T')] swap applied: jlp=$NATIVES_DIR jars=$JARS_DIR" >>"$WLOG"
fi

exec_log="[$(date '+%F %T')] exec $MCDIR/Java${JAVA_VER}/Contents/Home/bin/java"
echo "$exec_log" >>"$WLOG"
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
    rm -f "$MCDIR/native.jar" "$MCDIR"/*.part
    osascript -e 'display dialog "Refresh completed." buttons {"OK"} default button "OK" with title "Diagnostic"' || true
    ;;
  "Launch") break ;;
  esac
done

osascript -e 'display dialog "Setting up your environment. This may take a few minutes depending on your connection." buttons {"OK"} default button "OK" giving up after 8 with title "SERTWorkspace"' >/dev/null 2>&1 &
#for java_version in 8 17 21 25; do install_java "$java_version"; done
install_java "21" # ATLauncher requires
install_lwjgl_arm64 # arm64 only; no-op when current, ensures refresh can't strand it
create_wrapper
install_launcher

pkill -f "java .*$LAUNCHER" 2>/dev/null || true
cd "$LAUNCHER_DIR" || fail "Launcher directory is missing: $LAUNCHER_DIR"
log "Starting $LAUNCHER"
"$MCDIR/Java21/Contents/Home/bin/java" -jar "$LAUNCHER_DIR/$LAUNCHER" || {
  rc=$?
  # 130/143 mean we were deliberately stopped (e.g. "Kill & Continue"), not
  # that the launcher failed to start.
  if [[ "$rc" == "130" || "$rc" == "143" ]]; then
    log "Launcher stopped by a signal (rc=$rc); not a startup failure"
    exit 0
  fi
  fail "Failed to start, please try again."
}
log "[===== SETUP FINISHED =====]"
