#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
blue='\033[0;34m'
yellow='\033[0;33m'
plain='\033[0m'

xui_folder="${XUI_MAIN_FOLDER:=/usr/local/x-ui}"
xui_service="${XUI_SERVICE:=/etc/systemd/system}"

# Don't edit this config
b_source="${BASH_SOURCE[0]}"
while [ -h "$b_source" ]; do
    b_dir="$(cd -P "$(dirname "$b_source")" > /dev/null 2>&1 && pwd || pwd -P)"
    b_source="$(readlink "$b_source")"
    [[ $b_source != /* ]] && b_source="$b_dir/$b_source"
done
cur_dir="$(cd -P "$(dirname "$b_source")" > /dev/null 2>&1 && pwd || pwd -P)"
script_name=$(basename "$0")

# Check command exist function
_command_exists() {
    type "$1" &> /dev/null
}

# Fail, log and exit script function
_fail() {
    local msg=${1}
    echo -e "${red}${msg}${plain}"
    exit 2
}

# Records this run's outcome for the panel's web updater to poll, since it
# launches this script detached and has no other way to learn whether it
# finished. Written to a fixed path outside XUI_MAIN_FOLDER so it survives
# the update regardless of what happens to that folder. The EXIT trap below
# covers every exit path in this file, including the bare `exit 1`/`exit 2`
# calls that don't go through _fail.
xui_update_run_id="${XUI_UPDATE_RUN_ID:-0}"
[[ "${xui_update_run_id}" =~ ^[0-9]+$ ]] || xui_update_run_id="0"
xui_update_status_file="${XUI_UPDATE_STATUS_FILE:-/etc/x-ui/update-status.json}"
stage_dir=""
xui_rc_temp=""
xui_script_temp=""

_write_update_status() {
    local state="$1"
    local exit_code="$2"
    local status_dir
    status_dir="$(dirname "${xui_update_status_file}")"
    mkdir -p "${status_dir}" > /dev/null 2>&1
    local tmp_file="${xui_update_status_file}.tmp.$$"
    printf '{"runId":"%s","state":"%s","exitCode":%s,"finishedAt":%s}\n' \
        "${xui_update_run_id}" "${state}" "${exit_code}" "$(date +%s)" > "${tmp_file}" 2> /dev/null
    mv -f "${tmp_file}" "${xui_update_status_file}" > /dev/null 2>&1
}

_report_update_exit() {
    local code=$?
    [[ -z "${stage_dir:-}" ]] || rm -rf -- "${stage_dir}"
    [[ -z "${xui_rc_temp:-}" ]] || rm -f -- "${xui_rc_temp}"
    [[ -z "${xui_script_temp:-}" ]] || rm -f -- "${xui_script_temp}"
    if [[ "${code}" -eq 0 ]]; then
        _write_update_status "success" "0"
    else
        _write_update_status "failed" "${code}"
    fi
}
trap _report_update_exit EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# check root
[[ $EUID -ne 0 ]] && _fail "FATAL ERROR: Please run this script with root privilege."

if _command_exists curl; then
    curl_bin=$(which curl)
else
    _fail "ERROR: Command 'curl' not found."
fi
# Check OS and set release variable
if [[ -f /etc/os-release ]]; then
    source /etc/os-release
    release=$ID
elif [[ -f /usr/lib/os-release ]]; then
    source /usr/lib/os-release
    release=$ID
else
    _fail "Failed to check the system OS, please contact the author!"
fi
echo "The OS release is: $release"

arch() {
    case "$(uname -m)" in
        x86_64 | x64 | amd64) echo 'amd64' ;;
        i*86 | x86) echo '386' ;;
        armv8* | armv8 | arm64 | aarch64) echo 'arm64' ;;
        armv7* | armv7 | arm) echo 'armv7' ;;
        armv6* | armv6) echo 'armv6' ;;
        armv5* | armv5) echo 'armv5' ;;
        s390x) echo 's390x' ;;
        *) echo -e "${red}Unsupported CPU architecture!${plain}" && rm -f "${cur_dir}/${script_name}" > /dev/null 2>&1 && exit 2 ;;
    esac
}

echo "Arch: $(arch)"

cpu_supports_amd64_v3() {
    [[ "$(arch)" == "amd64" && -r /proc/cpuinfo ]] || return 1
    local flags f
    flags="$(grep -m1 '^flags[[:space:]]*:' /proc/cpuinfo 2> /dev/null || true)"
    [[ -n "$flags" ]] || return 1
    for f in avx avx2 bmi1 bmi2 f16c fma movbe popcnt sse4_2 xsave; do
        [[ " $flags " == *" $f "* ]] || return 1
    done
    [[ " $flags " == *" abm "* || " $flags " == *" lzcnt "* ]] || return 1
    return 0
}

release_arch() {
    local a
    a="$(arch)"
    if [[ "$a" == "amd64" ]] && cpu_supports_amd64_v3; then
        echo "amd64-v3"
    else
        echo "$a"
    fi
}

gen_random_string() {
    local length="$1"
    openssl rand -base64 $((length * 2)) \
        | tr -dc 'a-zA-Z0-9' \
        | head -c "$length"
}

xui_env_file_path() {
    case "${release}" in
        ubuntu | debian | armbian)
            echo "/etc/default/x-ui"
            ;;
        arch | manjaro | parch | alpine)
            echo "/etc/conf.d/x-ui"
            ;;
        *)
            echo "/etc/sysconfig/x-ui"
            ;;
    esac
}

load_xui_env() {
    local env_file
    env_file="$(xui_env_file_path)"
    if [[ -r "$env_file" ]]; then
        set -a
        # shellcheck disable=SC1090
        source "$env_file"
        set +a
    fi
}

# Resolve the existing parent and reject relative paths and the filesystem root.
normalize_xui_folder() {
    local folder="$1" parent name resolved
    while [[ "$folder" == */ && "$folder" != "/" ]]; do folder="${folder%/}"; done
    [[ "$folder" == /* && "$folder" != "/" ]] || return 1
    name="${folder##*/}"
    [[ "$name" != "." && "$name" != ".." ]] || return 1
    parent="${folder%/*}"
    parent="$(cd -- "${parent:-/}" && pwd -P)" || return 1
    folder="${parent%/}/${name}"
    if [[ -d "$folder" ]]; then
        resolved="$(cd -- "$folder" && pwd -P)" || return 1
        [[ "$resolved" != "/" ]] || return 1
    fi
    printf '%s\n' "$folder"
}

is_nonempty_regular_file() {
    [[ ! -L "$1" && -f "$1" && -s "$1" ]]
}

collect_xray_proxy_outbounds() {
    local cfg="${xui_folder}/bin/config.json"
    [[ -f "$cfg" ]] || return 0
    if command -v python3 > /dev/null 2>&1; then
        python3 - "$cfg" <<'PYEOF' 2> /dev/null
import json, sys, urllib.parse
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        doc = json.load(f)
except Exception:
    sys.exit(0)
seen = set()
for ob in doc.get("outbounds") or []:
    proto = str(ob.get("protocol") or "").lower().strip()
    if proto == "socks":
        scheme = "socks5h"
    elif proto == "http":
        scheme = "http"
    else:
        continue
    st = ob.get("settings") or {}
    servers = st.get("servers")
    entries = []
    if isinstance(servers, list) and servers:
        for s in servers:
            if not isinstance(s, dict):
                continue
            users = s.get("users") or []
            u = users[0].get("user", "") if users and isinstance(users[0], dict) else ""
            p = users[0].get("pass", "") if users and isinstance(users[0], dict) else ""
            entries.append((s.get("address", ""), s.get("port", 0), u, p))
    else:
        entries.append((st.get("address", ""), st.get("port", 0), st.get("user", ""), st.get("pass", "")))
    for addr, port, u, p in entries:
        addr = str(addr or "").strip()
        try:
            port = int(port)
        except Exception:
            continue
        if not addr or port <= 0 or port > 65535:
            continue
        host = f"[{addr}]" if ":" in addr and not addr.startswith("[") else addr
        auth = ""
        if u:
            auth = urllib.parse.quote(str(u), safe="")
            if p:
                auth += ":" + urllib.parse.quote(str(p), safe="")
            auth += "@"
        url = f"{scheme}://{auth}{host}:{port}"
        if url not in seen:
            seen.add(url)
            print(url)
PYEOF
    fi
}

resolve_github_curl_proxy() {
    [[ "${XUI_SKIP_PROXY_PROBE:-0}" == "1" ]] && return 0
    local probe_url="https://github.com/MaNixBlacks/x-ui/releases/latest"
    if [[ -n "${XUI_UPDATE_PROXY:-}" ]]; then
        if "${curl_bin}" -fsSIL --connect-timeout 6 --max-time 12 --proxy "${XUI_UPDATE_PROXY}" -o /dev/null "$probe_url" 2> /dev/null; then
            curl_cmd=("${curl_bin}" --proxy "${XUI_UPDATE_PROXY}")
            return 0
        fi
        echo -e "${yellow}Configured proxy ${XUI_UPDATE_PROXY} cannot reach GitHub; probing fallback outbounds...${plain}" >&2
    fi
    if "${curl_bin}" -fsSIL --connect-timeout 6 --max-time 10 -o /dev/null "$probe_url" 2> /dev/null; then
        curl_cmd=("${curl_bin}")
        return 0
    fi
    local proxy_url
    while IFS= read -r proxy_url; do
        [[ -n "$proxy_url" ]] || continue
        if "${curl_bin}" -fsSIL --connect-timeout 6 --max-time 12 --proxy "$proxy_url" -o /dev/null "$probe_url" 2> /dev/null; then
            XUI_UPDATE_PROXY="$proxy_url"
            export XUI_UPDATE_PROXY
            curl_cmd=("${curl_bin}" --proxy "$proxy_url")
            echo -e "${yellow}GitHub unreachable directly; using Xray outbound proxy: ${proxy_url}${plain}" >&2
            return 0
        fi
    done < <(collect_xray_proxy_outbounds)
    return 0
}

prepare_update_environment() {
    load_xui_env
    xui_folder="$(normalize_xui_folder "${XUI_MAIN_FOLDER-$xui_folder}")" || _fail "ERROR: Invalid XUI_MAIN_FOLDER."
    # GitHub downloads use the panel egress bridge (or sequential Xray outbounds fallback); IP lookups use plain curl.
    curl_cmd=("${curl_bin}")
    [[ -z "${XUI_UPDATE_PROXY:-}" ]] || curl_cmd+=(--proxy "${XUI_UPDATE_PROXY}")
    resolve_github_curl_proxy
}

PG_TARGET_MAJOR=18

pg_ensure_hba_password_auth() {
    local pg_db="$1"
    local hba_file
    hba_file=$(sudo -u postgres psql -tAc 'SHOW hba_file' 2> /dev/null | tr -d '[:space:]')
    [[ -n "$hba_file" && -f "$hba_file" ]] || return 1
    if ! grep -Eq "^host[[:space:]]+${pg_db}[[:space:]]+all[[:space:]]+127\.0\.0\.1/32[[:space:]]+(scram-sha-256|md5)" "$hba_file"; then
        local tmp_hba
        tmp_hba=$(mktemp) || return 1
        {
            echo "# Added by MaNixBlacks/x-ui for local TCP password authentication"
            echo "host    ${pg_db}    all    127.0.0.1/32    scram-sha-256"
            echo "host    ${pg_db}    all    ::1/128         scram-sha-256"
            cat "$hba_file"
        } > "$tmp_hba"
        chown --reference="$hba_file" "$tmp_hba" 2> /dev/null || chown postgres:postgres "$tmp_hba" 2> /dev/null || true
        chmod --reference="$hba_file" "$tmp_hba" 2> /dev/null || chmod 640 "$tmp_hba" 2> /dev/null || true
        mv -f "$tmp_hba" "$hba_file"
    fi
    sudo -u postgres psql -tAc 'SELECT pg_reload_conf()' > /dev/null 2>&1 || true
    return 0
}

wait_apt_locks() {
    [[ -d /var/lib/apt || -d /var/lib/dpkg ]] || return 0
    if command -v python3 > /dev/null 2>&1; then
        python3 - <<'PYAPT' >&2
import os, sys, time, signal, subprocess

LOCK_FILES = [
    "/var/lib/apt/lists/lock",
    "/var/lib/dpkg/lock",
    "/var/lib/dpkg/lock-frontend",
    "/var/cache/apt/archives/lock",
]
DPKG_LOCKS = {"/var/lib/dpkg/lock", "/var/lib/dpkg/lock-frontend"}
WATCH_FILES = ["/var/log/dpkg.log", "/var/lib/dpkg/status", "/var/lib/dpkg/updates"]
WATCH_DIRS = ["/var/lib/apt/lists/partial", "/var/cache/apt/archives/partial"]
PROTECTED_COMM = {"systemd", "init", "sshd", "x-ui", "xray", "postgres", "dockerd", "containerd"}

STUCK_IDLE_SEC = int(os.environ.get("XUI_APT_STUCK_SEC", "30"))
OLD_STUCK_IDLE_SEC = 15
OLD_AGE_SEC = 900
STOPPED_STUCK_SEC = 10
MAX_WAIT_ACTIVE_SEC = int(os.environ.get("XUI_APT_MAX_WAIT", "240"))
SAMPLE_INTERVAL = 5
CLK_TCK = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100

def log(msg):
    print(msg, flush=True)

def read_uptime():
    try:
        with open("/proc/uptime", "r") as f:
            return float(f.read().split()[0])
    except Exception:
        return 0.0

def read_proc_tree():
    procs = {}
    children = {}
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        pid = int(name)
        try:
            with open(f"/proc/{pid}/stat", "r") as f:
                s = f.read()
            lp = s.find("(")
            rp = s.rfind(")")
            comm = s[lp + 1:rp]
            fields = s[rp + 2:].split()
            state = fields[0]
            ppid = int(fields[1])
            cpu = int(fields[11]) + int(fields[12])
            start_ticks = int(fields[19])
            procs[pid] = (ppid, state, comm, cpu, start_ticks)
            children.setdefault(ppid, []).append(pid)
        except Exception:
            continue
    return procs, children

def my_ancestors(procs):
    anc = {1}
    pid = os.getpid()
    while pid > 1 and pid not in anc:
        anc.add(pid)
        info = procs.get(pid)
        if not info:
            break
        pid = info[0]
    return anc

def read_io(pid):
    rc = wc = rb = wb = 0
    try:
        with open(f"/proc/{pid}/io", "r") as f:
            for line in f:
                k, sep, v = line.partition(":")
                if not sep:
                    continue
                v = int(v.strip())
                if k == "rchar": rc = v
                elif k == "wchar": wc = v
                elif k == "read_bytes": rb = v
                elif k == "write_bytes": wb = v
    except Exception:
        pass
    return rc + wc, rb + wb

def find_lock_holders(exclude_pids, procs):
    by_devino = {}
    by_majminino = {}
    for p in LOCK_FILES:
        try:
            st = os.stat(p)
            by_devino[(st.st_dev, st.st_ino)] = p
            by_majminino[(os.major(st.st_dev), os.minor(st.st_dev), st.st_ino)] = p
        except OSError:
            continue
    if not by_devino:
        return {}

    holders = {}
    ofd_locks = set()
    try:
        with open("/proc/locks", "r") as f:
            for line in f:
                parts = line.split()
                if len(parts) < 6 or parts[1] == "->":
                    continue
                pid_s, dev_s = parts[4], parts[5]
                dparts = dev_s.split(":")
                if len(dparts) != 3:
                    continue
                try:
                    key = (int(dparts[0], 16), int(dparts[1], 16), int(dparts[2], 10))
                except ValueError:
                    continue
                lp = by_majminino.get(key)
                if not lp:
                    continue
                if pid_s.isdigit():
                    pid = int(pid_s)
                    if pid in procs and pid not in exclude_pids:
                        holders.setdefault(pid, set()).add(lp)
                    elif pid not in procs:
                        ofd_locks.add(lp)
                else:
                    ofd_locks.add(lp)
    except Exception:
        ofd_locks.update(by_devino.values())

    if ofd_locks:
        for pid in list(procs.keys()):
            if pid in exclude_pids:
                continue
            fddir = f"/proc/{pid}/fd"
            try:
                fds = os.listdir(fddir)
            except Exception:
                continue
            for fd in fds:
                fp = f"{fddir}/{fd}"
                try:
                    lnk = os.readlink(fp)
                except Exception:
                    continue
                if lnk in ofd_locks or lnk.endswith("/lock") or lnk.endswith("/lock-frontend"):
                    try:
                        st = os.stat(fp)
                        lp = by_devino.get((st.st_dev, st.st_ino))
                        if lp and lp in ofd_locks:
                            holders.setdefault(pid, set()).add(lp)
                    except Exception:
                        pass
    return holders

def fs_activity_sig():
    sig = []
    for p in WATCH_FILES:
        try:
            st = os.stat(p)
            sig.append((p, st.st_mtime_ns, st.st_size))
        except OSError:
            sig.append((p, 0, 0))
    for d in WATCH_DIRS:
        try:
            sz = mt = cnt = 0
            for ent in os.scandir(d):
                try:
                    st = ent.stat(follow_symlinks=False)
                    sz += st.st_size
                    if st.st_mtime_ns > mt:
                        mt = st.st_mtime_ns
                    cnt += 1
                except OSError:
                    pass
            sig.append((d, cnt, sz, mt))
        except OSError:
            sig.append((d, 0, 0, 0))
    return tuple(sig)

def subtree_pids(roots, children, exclude_pids):
    seen = set()
    stack = list(roots)
    while stack:
        p = stack.pop()
        if p in seen or p in exclude_pids:
            continue
        seen.add(p)
        for ch in children.get(p, []):
            stack.append(ch)
    return seen

def snapshot(holders, procs, children, exclude_pids):
    tree = subtree_pids(holders.keys(), children, exclude_pids)
    cpu = rw_char = rw_disk = 0
    for p in tree:
        info = procs.get(p)
        if not info:
            continue
        cpu += info[3]
        c, d = read_io(p)
        rw_char += c
        rw_disk += d
    return {
        "tree": frozenset(tree),
        "cpu": cpu,
        "rw_char": rw_char,
        "rw_disk": rw_disk,
        "fs": fs_activity_sig(),
    }

def terminate_pids(pids, procs):
    targets = [
        p for p in sorted(pids, reverse=True)
        if p > 1 and (procs.get(p, (0, "", ""))[2] not in PROTECTED_COMM)
    ]
    if not targets:
        return
    for p in targets:
        try:
            os.kill(p, signal.SIGTERM)
        except OSError:
            pass
    for _ in range(6):
        if not [p for p in targets if os.path.exists(f"/proc/{p}")]:
            return
        time.sleep(1)
    alive = [p for p in targets if os.path.exists(f"/proc/{p}")]
    for p in alive:
        try:
            os.kill(p, signal.SIGKILL)
        except OSError:
            pass
    for _ in range(4):
        if not [p for p in alive if os.path.exists(f"/proc/{p}")]:
            return
        time.sleep(1)

killed_dpkg_lock = False
for _pass in range(3):
    procs, children = read_proc_tree()
    excl = my_ancestors(procs)
    holders = find_lock_holders(excl, procs)
    if not holders:
        break

    up = read_uptime()
    desc = ", ".join(
        f"PID {p} ({procs.get(p, (0,'?','?'))[2]}, state={procs.get(p, (0,'?','?'))[1]}, age={max(0, int(up - (procs[p][4] / CLK_TCK))) if p in procs and up > 0 else 0}s)"
        for p in sorted(holders.keys())
    )
    log(f"Waiting for another apt/dpkg process: {desc}...")

    prev = snapshot(holders, procs, children, excl)
    idle_sec = stopped_sec = waited = 0
    did_kill = False

    while waited < MAX_WAIT_ACTIVE_SEC:
        time.sleep(SAMPLE_INTERVAL)
        waited += SAMPLE_INTERVAL
        procs, children = read_proc_tree()
        excl = my_ancestors(procs)
        holders = find_lock_holders(excl, procs)
        if not holders:
            log(f"apt/dpkg lock released after {waited}s.")
            break

        cur = snapshot(holders, procs, children, excl)
        progressed = (
            (cur["cpu"] - prev["cpu"] >= 10)
            or (cur["rw_char"] - prev["rw_char"] >= 4096)
            or (cur["rw_disk"] - prev["rw_disk"] >= 4096)
            or (cur["fs"] != prev["fs"])
            or (cur["tree"] != prev["tree"])
        )
        all_stopped = all((procs.get(p, (0, "S"))[1] in ("T", "t", "Z")) for p in holders)
        stopped_sec = (stopped_sec + SAMPLE_INTERVAL) if all_stopped else 0
        if progressed:
            idle_sec = 0
            if waited % 10 == 0:
                log(f"apt/dpkg still active ({waited}s), waiting...")
        else:
            idle_sec += SAMPLE_INTERVAL
            if waited % 10 == 0:
                log(f"apt/dpkg idle for {idle_sec}s, checking if stuck...")

        up = read_uptime()
        max_age = max(
            (max(0, int(up - (procs[p][4] / CLK_TCK))) for p in holders if p in procs and up > 0),
            default=0,
        )
        reason = ""
        if stopped_sec >= STOPPED_STUCK_SEC:
            reason = f"stopped/zombie for {stopped_sec}s"
        elif max_age >= OLD_AGE_SEC and idle_sec >= OLD_STUCK_IDLE_SEC:
            reason = f"age {max_age}s and idle {idle_sec}s"
        elif idle_sec >= STUCK_IDLE_SEC:
            reason = f"no progress for {idle_sec}s"

        prev = cur
        if reason:
            tree = subtree_pids(holders.keys(), children, excl)
            info_txt = ", ".join(f"PID {p} ({procs.get(p, (0,'','?'))[2]})" for p in sorted(holders.keys()))
            log(f"Terminating stuck apt/dpkg process ({reason}): {info_txt}...")
            if any(lset & DPKG_LOCKS for lset in holders.values()):
                killed_dpkg_lock = True
            terminate_pids(tree, procs)
            did_kill = True
            time.sleep(2)
            break

    if not did_kill:
        break

need_repair = killed_dpkg_lock
if not need_repair:
    try:
        aud = subprocess.run(["dpkg", "--audit"], capture_output=True, text=True, timeout=15)
        if (aud.stdout or "").strip():
            need_repair = True
    except Exception:
        pass

if need_repair:
    log("Repairing interrupted dpkg state (dpkg --configure -a)...")
    env = os.environ.copy()
    env["DEBIAN_FRONTEND"] = "noninteractive"
    subprocess.run(
        ["timeout", "120", "dpkg", "--configure", "-a", "--force-confdef", "--force-confold"],
        env=env,
        check=False,
    )
PYAPT
        return 0
    fi

    local waited=0
    while (( waited < 60 )); do
        local busy=0
        if command -v fuser > /dev/null 2>&1; then
            fuser /var/lib/apt/lists/lock /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/cache/apt/archives/lock > /dev/null 2>&1 && busy=1
        elif pgrep -x 'apt-get|apt|dpkg|unattended-upgr' > /dev/null 2>&1; then
            busy=1
        fi
        (( busy == 0 )) && return 0
        (( waited % 10 == 0 )) && echo -e "${yellow}Waiting for another apt/dpkg process to finish (${waited}s)...${plain}" >&2
        sleep 5
        waited=$((waited + 5))
    done
    return 0
}

apt_retry() {
    local attempt rc tmp_log
    tmp_log=$(mktemp) || tmp_log="/tmp/xui-apt-$$.log"
    for ((attempt = 1; attempt <= 24; attempt++)); do
        wait_apt_locks
        : > "$tmp_log"
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=30 "$@" 2>&1 | tee "$tmp_log" >&2
        rc=${PIPESTATUS[0]}
        if [[ $rc -eq 0 ]]; then
            rm -f "$tmp_log"
            return 0
        fi
        if grep -qiE 'dpkg was interrupted' "$tmp_log"; then
            echo -e "${yellow}dpkg was interrupted; running dpkg --configure -a...${plain}" >&2
            DEBIAN_FRONTEND=noninteractive timeout 120 dpkg --configure -a --force-confdef --force-confold >&2 || true
            continue
        fi
        if grep -qiE 'Could not get lock|Unable to lock|dpkg frontend lock|is held by process' "$tmp_log"; then
            echo -e "${yellow}apt lock busy (attempt ${attempt}/24); retrying in 5s...${plain}" >&2
            sleep 5
            continue
        fi
        rm -f "$tmp_log"
        return "$rc"
    done
    rm -f "$tmp_log"
    echo -e "${red}Timed out waiting for apt/dpkg lock.${plain}" >&2
    return 1
}

install_postgres_apt_pgdg() {
    if apt_retry install -y -q postgresql-common ca-certificates gnupg \
        && wait_apt_locks \
        && DEBIAN_FRONTEND=noninteractive /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y >&2 \
        && apt_retry install -y -q "postgresql-${PG_TARGET_MAJOR}"; then
        return 0
    fi
    rm -f /etc/apt/sources.list.d/pgdg.list /etc/apt/sources.list.d/pgdg.sources
    apt_retry update || true
    echo -e "${yellow}PostgreSQL ${PG_TARGET_MAJOR} is not available for this system; installing distro PostgreSQL.${plain}" >&2
    return 1
}

pg_tcp_ready() {
    local host="${1:-127.0.0.1}" port="${2:-5432}"
    if command -v pg_isready > /dev/null 2>&1; then
        pg_isready -h "$host" -p "$port" -q > /dev/null 2>&1
        return $?
    fi
    (exec 3<>"/dev/tcp/${host}/${port}") > /dev/null 2>&1
}

pg_detect_port() {
    local port=""
    port=$(sudo -u postgres psql -tAc 'SHOW port' 2> /dev/null | tr -d '[:space:]')
    if [[ "$port" =~ ^[0-9]+$ && "$port" -gt 0 && "$port" -le 65535 ]]; then
        printf '%s\n' "$port"
    else
        printf '5432\n'
    fi
}

pg_wait_ready() {
    local port="${1:-5432}" timeout="${2:-45}" old_start="${3:-}"
    local i cur_start
    for ((i = 0; i < timeout; i++)); do
        if pg_tcp_ready 127.0.0.1 "$port" && sudo -u postgres psql -p "$port" -tAc 'SELECT 1' > /dev/null 2>&1; then
            if [[ -z "$old_start" ]]; then
                return 0
            fi
            cur_start=$(sudo -u postgres psql -p "$port" -tAc 'SELECT pg_postmaster_start_time()' 2> /dev/null | tr -d '[:space:]')
            if [[ -n "$cur_start" && "$cur_start" != "$old_start" ]]; then
                return 0
            fi
        fi
        sleep 1
    done
    return 1
}

pg_restart_cluster() {
    local pg_conf="${1:-}"
    if [[ "$pg_conf" =~ ^/etc/postgresql/([^/]+)/([^/]+)/postgresql\.conf$ ]]; then
        local pg_ver="${BASH_REMATCH[1]}" pg_cluster="${BASH_REMATCH[2]}"
        local unit="postgresql@${pg_ver}-${pg_cluster}.service"
        if command -v systemctl > /dev/null 2>&1 && systemctl cat "$unit" > /dev/null 2>&1; then
            systemctl restart "$unit" >&2 && return 0
        fi
        if command -v pg_ctlcluster > /dev/null 2>&1; then
            pg_ctlcluster "$pg_ver" "$pg_cluster" restart >&2 && return 0
        fi
    fi
    if command -v systemctl > /dev/null 2>&1; then
        local cand
        for cand in postgresql-18 postgresql-17 postgresql-16 postgresql-15 postgresql-14 postgresql; do
            if systemctl is-active --quiet "$cand" 2> /dev/null || systemctl cat "${cand}.service" > /dev/null 2>&1; then
                systemctl restart "$cand" >&2 && return 0
            fi
        done
    elif command -v rc-service > /dev/null 2>&1; then
        rc-service postgresql restart >&2 && return 0
    fi
    return 1
}

pg_ensure_dsn_ready() {
    local dsn="${1:-}"
    local host="" port="5432"
    if [[ "$dsn" =~ @(\[[^\]]+\]|[^/:?]+)(:([0-9]+))?/ ]]; then
        host="${BASH_REMATCH[1]}"
        [[ -n "${BASH_REMATCH[3]}" ]] && port="${BASH_REMATCH[3]}"
    fi
    case "$host" in
        127.0.0.1 | localhost | "[::1]") ;;
        *) return 0 ;;
    esac
    if pg_tcp_ready 127.0.0.1 "$port"; then
        return 0
    fi
    echo -e "${yellow}PostgreSQL on 127.0.0.1:${port} is not ready yet; ensuring service is running...${plain}" >&2
    if command -v pg_lsclusters > /dev/null 2>&1 && command -v pg_ctlcluster > /dev/null 2>&1; then
        local c_ver c_name c_port c_status
        while read -r c_ver c_name c_port c_status _; do
            if [[ -n "$c_ver" && -n "$c_name" && "$c_status" == "down" ]]; then
                pg_ctlcluster "$c_ver" "$c_name" start >&2 || true
            fi
        done < <(pg_lsclusters -h 2> /dev/null)
    elif command -v systemctl > /dev/null 2>&1; then
        systemctl start postgresql >&2 2> /dev/null || true
    elif command -v rc-service > /dev/null 2>&1; then
        rc-service postgresql start >&2 2> /dev/null || true
    fi
    if pg_wait_ready "$port" 30 ""; then
        return 0
    fi
    echo -e "${red}PostgreSQL did not accept TCP connections on 127.0.0.1:${port} within 30s.${plain}" >&2
    command -v pg_lsclusters > /dev/null 2>&1 && pg_lsclusters >&2 || true
    return 1
}

tune_postgres_local() {
    command -v psql > /dev/null 2>&1 || return 0
    local pg_port pg_conf
    pg_port=$(pg_detect_port)
    pg_conf=$(sudo -u postgres psql -p "$pg_port" -tAc 'SHOW config_file' 2> /dev/null | tr -d '[:space:]')
    [[ -n "$pg_conf" && -f "$pg_conf" ]] || return 0
    local pg_dir conf_d dropin
    pg_dir="$(dirname "$pg_conf")"
    conf_d="${pg_dir}/conf.d"
    mkdir -p "$conf_d"
    dropin="${conf_d}/99-xui-tuning.conf"

    local mem_mb avail_mb
    mem_mb=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2> /dev/null || echo 2048)
    [[ "$mem_mb" =~ ^[0-9]+$ && "$mem_mb" -gt 0 ]] || mem_mb=2048
    avail_mb=$(awk '/^MemAvailable:/ {printf "%d", $2/1024}' /proc/meminfo 2> /dev/null || echo 0)
    [[ "$avail_mb" =~ ^[0-9]+$ ]] || avail_mb=0

    local shared_mb=$((mem_mb / 4))
    (( shared_mb < 256 )) && shared_mb=256
    (( shared_mb > 4096 )) && shared_mb=4096
    if (( avail_mb > 0 )); then
        local safe_shared=$((avail_mb / 2))
        (( safe_shared < 128 )) && safe_shared=128
        (( shared_mb > safe_shared )) && shared_mb=$safe_shared
    fi

    local eff_mb=$((mem_mb * 60 / 100))
    (( eff_mb < 512 )) && eff_mb=512
    (( eff_mb > 16384 )) && eff_mb=16384

    local work_mb=16
    (( mem_mb >= 8192 )) && work_mb=32
    local maint_mb=256
    (( mem_mb >= 8192 )) && maint_mb=512

    local cur_listen cur_sync
    cur_listen=$(sudo -u postgres psql -p "$pg_port" -tAc 'SHOW listen_addresses' 2> /dev/null | tr -d '[:space:]')
    cur_sync=$(sudo -u postgres psql -p "$pg_port" -tAc 'SHOW synchronous_commit' 2> /dev/null | tr -d '[:space:]')

    local tmp_dropin
    tmp_dropin=$(mktemp) || return 1
    cat > "$tmp_dropin" << EOF
# Managed by MaNixBlacks/x-ui — tuned for 100k-200k VPN clients
max_connections = 100
shared_buffers = ${shared_mb}MB
effective_cache_size = ${eff_mb}MB
work_mem = ${work_mb}MB
maintenance_work_mem = ${maint_mb}MB
synchronous_commit = off
wal_compression = on
checkpoint_completion_target = 0.9
max_wal_size = 2GB
min_wal_size = 512MB
random_page_cost = 1.1
autovacuum_max_workers = 4
autovacuum_naptime = 15s
autovacuum_vacuum_cost_limit = 1000
EOF
    if [[ -z "$cur_listen" ]]; then
        echo "listen_addresses = 'localhost'" >> "$tmp_dropin"
    fi

    local need_include=0
    if ! grep -Eq "^[[:space:]]*include_dir[[:space:]]*=[[:space:]]*'conf\.d'" "$pg_conf"; then
        need_include=1
    fi

    if (( need_include == 0 )) && [[ -f "$dropin" ]] && cmp -s "$tmp_dropin" "$dropin" \
        && [[ "$cur_sync" == "off" ]] && pg_tcp_ready 127.0.0.1 "$pg_port"; then
        rm -f "$tmp_dropin"
        echo -e "${green}PostgreSQL tuning already active (${dropin}, shared_buffers=${shared_mb}MB, synchronous_commit=off).${plain}" >&2
        return 0
    fi

    local backup_dropin=""
    if [[ -f "$dropin" ]]; then
        backup_dropin=$(mktemp) || backup_dropin=""
        [[ -n "$backup_dropin" ]] && cp -a "$dropin" "$backup_dropin" 2> /dev/null || backup_dropin=""
    fi

    local old_start
    old_start=$(sudo -u postgres psql -p "$pg_port" -tAc 'SELECT pg_postmaster_start_time()' 2> /dev/null | tr -d '[:space:]')

    mv -f "$tmp_dropin" "$dropin"
    chmod 644 "$dropin"
    chown postgres:postgres "$dropin" 2> /dev/null || true

    if (( need_include == 1 )); then
        printf "\ninclude_dir = 'conf.d'\n" >> "$pg_conf"
    fi

    if pg_restart_cluster "$pg_conf" && pg_wait_ready "$pg_port" 45 "$old_start"; then
        [[ -n "$backup_dropin" ]] && rm -f "$backup_dropin"
        echo -e "${green}PostgreSQL tuned for high client counts (${dropin}, shared_buffers=${shared_mb}MB, synchronous_commit=off).${plain}" >&2
        return 0
    fi

    echo -e "${yellow}Warning: PostgreSQL failed to restart with tuned settings (${dropin}, shared_buffers=${shared_mb}MB); rolling back tuning...${plain}" >&2
    if [[ -n "$backup_dropin" && -f "$backup_dropin" ]]; then
        mv -f "$backup_dropin" "$dropin"
        chmod 644 "$dropin"
        chown postgres:postgres "$dropin" 2> /dev/null || true
    else
        rm -f "$dropin"
    fi
    pg_restart_cluster "$pg_conf" || true
    if pg_wait_ready "$pg_port" 30 ""; then
        echo -e "${yellow}PostgreSQL restored to previous settings and accepting connections on 127.0.0.1:${pg_port}.${plain}" >&2
        return 0
    fi
    echo -e "${red}PostgreSQL failed to recover after rollback on 127.0.0.1:${pg_port}.${plain}" >&2
    return 1
}

install_postgres_local_for_update() {
    local pg_user="xui_$(gen_random_string 8 | tr '[:upper:]' '[:lower:]')"
    local pg_pass="$(gen_random_string 24)"
    local pg_db="xui"
    local pg_host="127.0.0.1"
    local pg_port="5432"
    local pg_service="postgresql"

    if ! command -v psql > /dev/null 2>&1 || ! id -u postgres > /dev/null 2>&1; then
        echo -e "${yellow}Installing PostgreSQL locally...${plain}" >&2
        case "${release}" in
            ubuntu | debian | armbian)
                apt_retry update && apt_retry install -y -q sudo || return 1
                install_postgres_apt_pgdg || apt_retry install -y -q postgresql || return 1
                ;;
            fedora | amzn | virtuozzo | rhel | almalinux | rocky | ol)
                dnf install -y -q sudo postgresql-server postgresql-contrib >&2 || return 1
                [[ -d /var/lib/pgsql/data && -f /var/lib/pgsql/data/PG_VERSION ]] || postgresql-setup --initdb >&2 || return 1
                ;;
            arch | manjaro | parch)
                pacman -Sy --noconfirm sudo postgresql >&2 || return 1
                [[ -f /var/lib/postgres/data/PG_VERSION ]] || sudo -u postgres initdb -D /var/lib/postgres/data >&2 || return 1
                ;;
            alpine)
                apk add --no-cache sudo postgresql postgresql-contrib >&2 || return 1
                [[ -f /var/lib/postgresql/data/PG_VERSION ]] || /etc/init.d/postgresql setup >&2 || return 1
                rc-update add postgresql default >&2 2> /dev/null || true
                rc-service postgresql start >&2 || return 1
                ;;
            *)
                echo -e "${red}Unsupported distro for automatic PostgreSQL install: ${release}${plain}" >&2
                return 1
                ;;
        esac
    fi

    if [[ "${release}" != "alpine" ]]; then
        systemctl enable "${pg_service}" >&2 2> /dev/null || true
        systemctl start "${pg_service}" >&2 || return 1
    fi

    if command -v pg_lsclusters > /dev/null 2>&1 && command -v pg_ctlcluster > /dev/null 2>&1; then
        local c_ver c_name c_port c_status
        while read -r c_ver c_name c_port c_status _; do
            if [[ -n "$c_ver" && -n "$c_name" && "$c_status" == "down" ]]; then
                pg_ctlcluster "$c_ver" "$c_name" start >&2 || true
            fi
        done < <(pg_lsclusters -h 2> /dev/null)
    fi

    local i
    for ((i = 0; i < 30; i++)); do
        sudo -u postgres psql -tAc 'SELECT 1' > /dev/null 2>&1 && break
        sleep 1
    done
    sudo -u postgres psql -tAc 'SELECT 1' > /dev/null 2>&1 || return 1

    pg_port=$(pg_detect_port)

    local existing_owner
    existing_owner=$(sudo -u postgres psql -p "${pg_port}" -tAc "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname='${pg_db}'" 2> /dev/null | tr -d '[:space:]')
    if [[ -n "${existing_owner}" && "${existing_owner}" != "postgres" ]]; then
        pg_user="${existing_owner}"
    fi
    sudo -u postgres psql -p "${pg_port}" -tAc "SELECT 1 FROM pg_roles WHERE rolname='${pg_user}'" 2> /dev/null \
        | grep -q 1 \
        || sudo -u postgres psql -p "${pg_port}" -c "CREATE USER \"${pg_user}\" WITH PASSWORD '${pg_pass}';" >&2 || return 1
    local existing_enc=""
    existing_enc=$(sudo -u postgres psql -p "${pg_port}" -tAc \
        "SELECT pg_encoding_to_char(encoding) FROM pg_database WHERE datname='${pg_db}'" 2> /dev/null \
        | tr -d '[:space:]')
    if [[ -n "${existing_enc}" && "${existing_enc}" != "UTF8" ]]; then
        local existing_rows="" tbl cnt
        if sudo -u postgres psql -p "${pg_port}" -d "${pg_db}" -tAc "SELECT 1" > /dev/null 2>&1; then
            existing_rows=0
            for tbl in inbounds users; do
                if sudo -u postgres psql -p "${pg_port}" -d "${pg_db}" -tAc \
                    "SELECT 1 FROM pg_tables WHERE schemaname='public' AND tablename='${tbl}'" 2> /dev/null | grep -q 1; then
                    cnt=$(sudo -u postgres psql -p "${pg_port}" -d "${pg_db}" -tAc \
                        "SELECT COUNT(*) FROM public.\"${tbl}\"" 2> /dev/null | tr -d '[:space:]')
                    if [[ "$cnt" =~ ^[0-9]+$ ]]; then
                        existing_rows=$((existing_rows + cnt))
                    else
                        existing_rows="unknown"
                        break
                    fi
                fi
            done
        fi
        if [[ "${existing_rows}" == "0" ]]; then
            echo -e "${yellow}Existing PostgreSQL database \"${pg_db}\" uses ${existing_enc} encoding (empty); recreating with UTF8...${plain}" >&2
            sudo -u postgres psql -p "${pg_port}" -c \
                "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='${pg_db}' AND pid <> pg_backend_pid();" \
                > /dev/null 2>&1 || true
            sudo -u postgres psql -p "${pg_port}" -c "DROP DATABASE IF EXISTS \"${pg_db}\";" >&2 || return 1
        else
            echo -e "${red}ERROR: Existing PostgreSQL database \"${pg_db}\" uses ${existing_enc} encoding (must be UTF8) and is not empty (rows=${existing_rows:-unknown}).${plain}" >&2
            return 1
        fi
    fi

    local db_created=0
    for ((i = 0; i < 5; i++)); do
        if sudo -u postgres psql -p "${pg_port}" -tAc "SELECT 1 FROM pg_database WHERE datname='${pg_db}'" 2> /dev/null | grep -q 1; then
            db_created=1
            break
        fi
        if sudo -u postgres psql -p "${pg_port}" -c \
            "CREATE DATABASE \"${pg_db}\" OWNER \"${pg_user}\" ENCODING 'UTF8' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0;" >&2 \
            || sudo -u postgres psql -p "${pg_port}" -c \
                "CREATE DATABASE \"${pg_db}\" OWNER \"${pg_user}\" ENCODING 'UTF8' TEMPLATE template0;" >&2; then
            db_created=1
            break
        fi
        sleep 2
    done
    (( db_created == 1 )) || return 1
    sudo -u postgres psql -p "${pg_port}" -c "ALTER DATABASE \"${pg_db}\" SET client_encoding TO 'UTF8';" > /dev/null 2>&1 || true
    sudo -u postgres psql -p "${pg_port}" -c "ALTER USER \"${pg_user}\" WITH PASSWORD '${pg_pass}';" >&2 || return 1

    pg_ensure_hba_password_auth "${pg_db}" || true
    tune_postgres_local || true

    if ! pg_wait_ready "${pg_port}" 30 ""; then
        echo -e "${red}PostgreSQL is not accepting TCP connections on ${pg_host}:${pg_port}.${plain}" >&2
        command -v pg_lsclusters > /dev/null 2>&1 && pg_lsclusters >&2 || true
        return 1
    fi

    local pg_pass_enc
    pg_pass_enc=$(printf '%s' "${pg_pass}" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's/@/%40/g' -e 's|/|%2F|g' -e 's/?/%3F/g' -e 's/#/%23/g')
    echo "postgres://${pg_user}:${pg_pass_enc}@${pg_host}:${pg_port}/${pg_db}?sslmode=disable"
    return 0
}

write_xui_postgres_env() {
    local env_file="$1"
    local dsn="$2"
    install -d -m 755 "$(dirname "$env_file")"
    local tmp_env
    tmp_env=$(mktemp) || return 1
    if [[ -f "$env_file" ]]; then
        grep -Ev '^[[:space:]]*(export[[:space:]]+)?XUI_DB_(TYPE|DSN)=' "$env_file" > "$tmp_env" || true
    fi
    {
        echo "XUI_DB_TYPE=postgres"
        echo "XUI_DB_DSN=${dsn}"
    } >> "$tmp_env"
    chmod 600 "$tmp_env"
    mv -f "$tmp_env" "$env_file"
}

ensure_postgres_and_migrate_sqlite() {
    local env_file db_folder sqlite_db
    env_file="$(xui_env_file_path)"
    db_folder="${XUI_DB_FOLDER:-/etc/x-ui}"
    sqlite_db="${db_folder%/}/x-ui.db"

    if [[ "${XUI_DB_TYPE:-}" == "postgres" && -n "${XUI_DB_DSN:-}" ]]; then
        echo -e "${green}PostgreSQL backend already configured (${env_file}). Applying tuning...${plain}"
        tune_postgres_local || true
        return 0
    fi

    echo -e "${yellow}SQLite / non-PostgreSQL backend detected — setting up PostgreSQL...${plain}"
    local env_backup=""
    if [[ -f "$env_file" ]]; then
        env_backup="${env_file}.pre-pg-backup.$(date +%Y%m%d-%H%M%S)"
        cp -a "$env_file" "$env_backup"
    fi

    local pg_dsn="${XUI_DB_DSN:-}"
    if [[ -z "$pg_dsn" ]]; then
        pg_dsn=$(install_postgres_local_for_update) || _fail "ERROR: Automatic PostgreSQL installation failed; SQLite database was left untouched."
    fi

    if [[ -f "$sqlite_db" ]]; then
        local db_backup="${sqlite_db}.pre-pg-backup.$(date +%Y%m%d-%H%M%S)"
        echo -e "${green}Backing up SQLite database to ${db_backup}...${plain}"
        cp -a "$sqlite_db" "$db_backup" || _fail "ERROR: Failed to back up ${sqlite_db}"
        [[ -f "${sqlite_db}-wal" ]] && cp -a "${sqlite_db}-wal" "${db_backup}-wal" 2> /dev/null || true
        [[ -f "${sqlite_db}-shm" ]] && cp -a "${sqlite_db}-shm" "${db_backup}-shm" 2> /dev/null || true

        echo -e "${green}Migrating SQLite (${sqlite_db}) -> PostgreSQL...${plain}"
        if ! pg_ensure_dsn_ready "$pg_dsn"; then
            if [[ -n "$env_backup" && -f "$env_backup" ]]; then
                cp -a "$env_backup" "$env_file"
            fi
            _fail "ERROR: PostgreSQL is unreachable before migration; original SQLite DB and backup (${db_backup}) are untouched."
        fi
        local migrate_out=""
        if ! migrate_out=$(env -u XUI_DB_TYPE -u XUI_DB_DSN "${xui_folder}/x-ui" migrate-db --src "$sqlite_db" --dsn "$pg_dsn" 2>&1); then
            [[ -n "$migrate_out" ]] && printf '%s\n' "$migrate_out" >&2
            if [[ -n "$env_backup" && -f "$env_backup" ]]; then
                cp -a "$env_backup" "$env_file"
            fi
            _fail "ERROR: SQLite -> PostgreSQL migration failed! Original SQLite DB and backup (${db_backup}) are untouched."
        fi
        [[ -n "$migrate_out" ]] && printf '%s\n' "$migrate_out"
        echo -e "${green}SQLite -> PostgreSQL data migration succeeded (backup kept at ${db_backup}).${plain}"
    fi

    if ! write_xui_postgres_env "$env_file" "$pg_dsn"; then
        if [[ -n "$env_backup" && -f "$env_backup" ]]; then
            cp -a "$env_backup" "$env_file"
        fi
        _fail "ERROR: Failed to write PostgreSQL config to ${env_file}."
    fi

    export XUI_DB_TYPE=postgres
    export XUI_DB_DSN="${pg_dsn}"
    echo -e "${green}Panel switched to PostgreSQL (${env_file}).${plain}"
}

run_xui_migrate() {
    local attempt out rc=0 pg_port=""
    for ((attempt = 1; attempt <= 12; attempt++)); do
        if out=$("${xui_folder}/x-ui" migrate 2>&1); then
            [[ -n "$out" ]] && printf '%s\n' "$out"
            return 0
        fi
        rc=$?
        if grep -qiE 'SQLSTATE 55P03|database is busy|could not obtain lock' <<< "$out"; then
            echo -e "${yellow}Database lock busy (PostgreSQL autovacuum/analyze after bulk copy); retrying x-ui migrate (${attempt}/12)...${plain}" >&2
            if (( attempt >= 2 )) && [[ "${XUI_DB_TYPE:-}" == "postgres" ]] && command -v psql > /dev/null 2>&1; then
                pg_port=$(pg_detect_port)
                sudo -u postgres psql -p "${pg_port}" -tAc \
                    "SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE datname = 'xui' AND backend_type = 'autovacuum worker';" \
                    > /dev/null 2>&1 || true
            fi
            sleep 3
            continue
        fi
        [[ -n "$out" ]] && printf '%s\n' "$out" >&2
        return "$rc"
    done
    [[ -n "$out" ]] && printf '%s\n' "$out" >&2
    return "$rc"
}

install_base() {
    echo -e "${green}Updating and install dependency packages...${plain}"
    case "${release}" in
        ubuntu | debian | armbian)
            apt_retry update > /dev/null 2>&1 && apt_retry install -y -q curl tar tzdata socat openssl > /dev/null 2>&1 &&
                apt_retry install -y -q --no-install-recommends cron > /dev/null 2>&1
            ;;
        fedora | amzn | virtuozzo | rhel | almalinux | rocky | ol)
            dnf makecache -y > /dev/null 2>&1 && dnf install -y -q cronie curl tar tzdata socat openssl > /dev/null 2>&1
            ;;
        centos)
            if [[ "${VERSION_ID}" =~ ^7 ]]; then
                yum makecache -y > /dev/null 2>&1 && yum install -y -q cronie curl tar tzdata socat openssl > /dev/null 2>&1
            else
                dnf makecache -y > /dev/null 2>&1 && dnf install -y -q cronie curl tar tzdata socat openssl > /dev/null 2>&1
            fi
            ;;
        arch | manjaro | parch)
            pacman -Sy --noconfirm cronie curl tar tzdata socat openssl > /dev/null 2>&1
            ;;
        opensuse-tumbleweed | opensuse-leap)
            zypper refresh > /dev/null 2>&1 && zypper -q install -y cron curl tar timezone socat openssl > /dev/null 2>&1
            ;;
        alpine)
            apk update > /dev/null 2>&1 && apk add dcron curl tar tzdata socat openssl > /dev/null 2>&1
            ;;
        *)
            apt_retry update > /dev/null 2>&1 && apt_retry install -y -q cron curl tar tzdata socat openssl > /dev/null 2>&1
            ;;
    esac
}

config_after_update() {
    local panel_needs_restart=0

    echo -e "${yellow}x-ui settings:${plain}"
    ${xui_folder}/x-ui setting -show

    # Properly detect empty cert by checking if cert: line exists and has content after it
    local existing_cert=$(${xui_folder}/x-ui setting -getCert 2> /dev/null | grep 'cert:' | awk -F': ' '{print $2}' | tr -d '[:space:]')
    local settings existing_webBasePath
    if ! settings=$("${xui_folder}/x-ui" setting -show) ||
        ! existing_webBasePath=$(printf '%s\n' "$settings" | awk '
            /^get .* failed, error info:/ { failed = 1 }
            /^hasDefaultCredential: (true|false)$/ { credentials++ }
            /^port: [0-9]+$/ { ports++ }
            /^webBasePath:/ { paths++; sub(/^webBasePath: ?/, ""); path = $0 }
            END {
                if (failed || credentials != 1 || ports != 1 || paths != 1 || (path != "" && path !~ /^\//)) exit 1
                print path
            }'); then
        echo -e "${red}Unable to read webBasePath; leaving existing settings unchanged.${plain}" >&2
        return 1
    fi
    existing_webBasePath=${existing_webBasePath#/}
    local existing_port=$(printf '%s\n' "$settings" | awk '/^port: / {print $2}')

    # Get server IP
    local URL_lists=(
        "https://api4.ipify.org"
        "https://ipv4.icanhazip.com"
        "https://v4.api.ipinfo.io/ip"
        "https://ipv4.myexternalip.com/raw"
        "https://4.ident.me"
        "https://check-host.net/ip"
    )
    local server_ip=""
    for ip_address in "${URL_lists[@]}"; do
        local response=$(curl -s -w "\n%{http_code}" --max-time 3 "${ip_address}" 2> /dev/null)
        local http_code=$(echo "$response" | tail -n1)
        local ip_result=$(echo "$response" | sed '$d' | tr -d '[:space:]"')
        if [[ "${http_code}" == "200" && "${ip_result}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            server_ip="${ip_result}"
            break
        fi
    done

    # Only used to print the access URL; never prompt, the web updater has no TTY.
    if [[ -z "$server_ip" ]]; then
        server_ip=$(hostname -I 2> /dev/null | awk '{print $1}')
        server_ip="${server_ip:-<server-ip>}"
    fi

    # Only an unset or default root path needs initialization.
    if [[ -z "$existing_webBasePath" ]]; then
        echo -e "${yellow}WebBasePath is missing or set to root. Generating a new one...${plain}"
        local config_webBasePath=$(gen_random_string 18)
        ${xui_folder}/x-ui setting -webBasePath "${config_webBasePath}"
        existing_webBasePath="${config_webBasePath}"
        panel_needs_restart=1
        echo -e "${green}New WebBasePath: ${config_webBasePath}${plain}"
    fi

    # An update only updates the panel: TLS stays exactly as configured. Set it up
    # explicitly from the x-ui menu (SSL Certificate Management).
    local access_scheme="http" access_host="${server_ip}"
    if [[ -n "$existing_cert" ]]; then
        access_scheme="https"
        access_host=$(basename "$(dirname "$existing_cert")")
    fi
    echo ""
    echo -e "${green}═══════════════════════════════════════════${plain}"
    echo -e "${green}     Panel Access Information              ${plain}"
    echo -e "${green}═══════════════════════════════════════════${plain}"
    echo -e "${green}Access URL: ${access_scheme}://${access_host}:${existing_port}/${existing_webBasePath}${plain}"
    echo -e "${green}═══════════════════════════════════════════${plain}"
    if [[ -z "$existing_cert" ]]; then
        echo -e "${yellow}No SSL certificate is configured; the panel is served over HTTP.${plain}"
        echo -e "${yellow}Run 'x-ui' and choose SSL Certificate Management to set one up.${plain}"
    fi

    if [[ "$panel_needs_restart" -eq 1 ]]; then
        echo -e "${yellow}Restarting panel to apply the new web base path...${plain}"
        systemctl restart x-ui 2> /dev/null || rc-service x-ui restart 2> /dev/null
    fi
}

# Delegate only to releases that can honor and persist the administrator's choice.
setup_fail2ban() {
    if [[ ! -x /usr/bin/x-ui ]] || ! grep -Fq 'setup_fail2ban_for_lifecycle()' /usr/bin/x-ui; then
        echo -e "${yellow}This release does not support the persistent IP Limit setup policy. Skipping automatic setup.${plain}"
        return 0
    fi
    if ! /usr/bin/x-ui setup-fail2ban update; then
        echo -e "${yellow}Fail2ban setup did not finish. Use the IP Limit menu to check its configuration.${plain}"
    fi
    return 0
}

# Automatically tune Linux NIC RPS/RFS queues for any server size (2..256+ CPUs,
# single- or multi-NUMA, single-queue KVM VPS or high-core bare metal). Persists
# across reboots via systemd/OpenRC and never fails installation in containers.
setup_network_rps() {
    local rps_script="/usr/local/bin/x-ui-tune-rps.sh"
    local rps_tmp="${rps_script}.tmp.$$"

    cat > "$rps_tmp" << 'XUI_RPS_SCRIPT'
#!/usr/bin/env bash
# Managed by MaNixBlacks/x-ui — adaptive Linux TCP low-latency & RPS/RFS queue tuning.
set -u
shopt -s nullglob

# --- Low-latency VPN TCP tuning (safe on any kernel/VPS; skipped silently if /proc/sys is RO) ---
apply_tcp_latency_tuning() {
    local applied_tcp="" cur_tfo new_tfo cur_cc avail_cc want_bbr=0
    if [[ -w /proc/sys/net/ipv4/tcp_fastopen ]]; then
        cur_tfo=$(cat /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null || echo 0)
        if [[ "$cur_tfo" =~ ^[0-9]+$ ]]; then
            new_tfo=$((cur_tfo | 3))
            if (( new_tfo != cur_tfo )); then
                echo "$new_tfo" > /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null && applied_tcp+=" tcp_fastopen=${new_tfo}" || true
            fi
        fi
    fi
    if [[ -w /proc/sys/net/ipv4/tcp_slow_start_after_idle ]]; then
        if [[ "$(cat /proc/sys/net/ipv4/tcp_slow_start_after_idle 2>/dev/null || echo 1)" != "0" ]]; then
            echo 0 > /proc/sys/net/ipv4/tcp_slow_start_after_idle 2>/dev/null && applied_tcp+=" slow_start_after_idle=0" || true
        fi
    fi
    if [[ -w /proc/sys/net/ipv4/tcp_notsent_lowat ]]; then
        local cur_lowat
        cur_lowat=$(cat /proc/sys/net/ipv4/tcp_notsent_lowat 2>/dev/null || echo 0)
        if [[ "$cur_lowat" =~ ^[0-9]+$ ]] && (( cur_lowat == 0 || cur_lowat > 131072 )); then
            echo 131072 > /proc/sys/net/ipv4/tcp_notsent_lowat 2>/dev/null && applied_tcp+=" notsent_lowat=131072" || true
        fi
    fi
    if [[ -w /proc/sys/net/ipv4/tcp_mtu_probing ]]; then
        if [[ "$(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null || echo 0)" == "0" ]]; then
            echo 1 > /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null && applied_tcp+=" mtu_probing=1" || true
        fi
    fi
    if [[ -r /proc/sys/net/ipv4/tcp_available_congestion_control && -w /proc/sys/net/ipv4/tcp_congestion_control ]]; then
        avail_cc=" $(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true) "
        cur_cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || true)
        if [[ "$avail_cc" == *" bbr "* && ( "$cur_cc" == "cubic" || "$cur_cc" == "reno" ) ]]; then
            want_bbr=1
            if [[ -w /proc/sys/net/core/default_qdisc ]]; then
                echo fq > /proc/sys/net/core/default_qdisc 2>/dev/null || true
            fi
            echo bbr > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null && applied_tcp+=" cc=bbr" || true
        elif [[ "$cur_cc" == "bbr" ]]; then
            want_bbr=1
        fi
    fi

    if [[ -d /etc/sysctl.d && -w /etc/sysctl.d ]]; then
        local conf="/etc/sysctl.d/99-xui-network.conf"
        local tmp="${conf}.tmp.$$"
        {
            echo "# Managed by MaNixBlacks/x-ui — low-latency VPN TCP tuning"
            echo "net.ipv4.tcp_fastopen = 3"
            echo "net.ipv4.tcp_slow_start_after_idle = 0"
            echo "net.ipv4.tcp_notsent_lowat = 131072"
            echo "net.ipv4.tcp_mtu_probing = 1"
            if (( want_bbr == 1 )); then
                echo "net.core.default_qdisc = fq"
                echo "net.ipv4.tcp_congestion_control = bbr"
            fi
        } > "$tmp" 2>/dev/null && mv -f "$tmp" "$conf" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
    fi

    if [[ -n "$applied_tcp" ]]; then
        echo "Network TCP latency tuned:${applied_tcp}"
    fi
}
apply_tcp_latency_tuning

NCPU=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
[[ "$NCPU" =~ ^[0-9]+$ ]] && (( NCPU > 1 )) || exit 0

MEM_MB=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 2048)
[[ "$MEM_MB" =~ ^[0-9]+$ && "$MEM_MB" -gt 0 ]] || MEM_MB=2048

# Format exact Linux bitmap_parse 32-bit comma-separated hex cpumask for any CPU count (2..1024+).
build_cpumask() {
    local n="$1"
    local full_words=$((n / 32))
    local rem=$((n % 32))
    local out="" i
    if (( rem == 31 )); then
        out="7fffffff"
    elif (( rem > 0 )); then
        out=$(printf '%x' $(( (1 << rem) - 1 )))
    fi
    for ((i = 0; i < full_words; i++)); do
        if [[ -n "$out" ]]; then
            out="${out},ffffffff"
        else
            out="ffffffff"
        fi
    done
    printf '%s\n' "${out:-0}"
}

count_mask_bits() {
    local hex="${1//,/}"
    hex="${hex//[[:space:]]/}"
    local i ch cnt=0
    for ((i = 0; i < ${#hex}; i++)); do
        ch="${hex:i:1}"
        case "${ch,,}" in
            0) ;;
            1|2|4|8) cnt=$((cnt + 1)) ;;
            3|5|6|9|a|c) cnt=$((cnt + 2)) ;;
            7|b|d|e) cnt=$((cnt + 3)) ;;
            f) cnt=$((cnt + 4)) ;;
        esac
    done
    printf '%d\n' "$cnt"
}

expand_lower_ifaces() {
    local dev="$1" depth="${2:-0}" lower target found=0
    if (( depth < 4 )); then
        for lower in "/sys/class/net/${dev}"/lower_*; do
            [[ -L "$lower" ]] || continue
            target=$(basename "$(readlink -f "$lower" 2>/dev/null)" 2>/dev/null || true)
            if [[ -n "$target" && "$target" != "lo" && "$target" != "$dev" ]]; then
                expand_lower_ifaces "$target" $((depth + 1))
                found=1
            fi
        done
    fi
    if (( found == 0 )) && [[ -n "$dev" && "$dev" != "lo" ]]; then
        printf '%s\n' "$dev"
    fi
}

collect_wan_ifaces() {
    local raw_devs=() dev resolved seen=" "
    if command -v ip >/dev/null 2>&1; then
        while IFS= read -r dev; do
            [[ -n "$dev" ]] && raw_devs+=("$dev")
        done < <(
            {
                ip -o -4 route show default 2>/dev/null || true
                ip -o -6 route show default 2>/dev/null || true
            } | awk '{for (i=1; i<=NF; i++) if ($i=="dev" && i+1<=NF) print $(i+1)}' | sort -u
        )
    fi
    if (( ${#raw_devs[@]} == 0 )) && [[ -r /proc/net/route ]]; then
        while IFS= read -r dev; do
            [[ -n "$dev" ]] && raw_devs+=("$dev")
        done < <(awk 'NR>1 && $2=="00000000" {print $1}' /proc/net/route 2>/dev/null | sort -u)
    fi
    for dev in "${raw_devs[@]}"; do
        while IFS= read -r resolved; do
            if [[ -n "$resolved" && "$resolved" != "lo" && "$seen" != *" ${resolved} "* ]]; then
                seen="${seen}${resolved} "
                printf '%s\n' "$resolved"
            fi
        done < <(expand_lower_ifaces "$dev" 0)
    done
}

# Scale global RFS table up to 262,144 flows (only ~1-3 MB total kernel RAM even on 128-core nodes).
RFS_GLOBAL=32768
if (( MEM_MB >= 32768 || NCPU >= 32 )); then
    RFS_GLOBAL=262144
elif (( MEM_MB >= 8192 || NCPU >= 8 )); then
    RFS_GLOBAL=131072
elif (( MEM_MB >= 2560 || NCPU >= 4 )); then
    RFS_GLOBAL=65536
fi

IS_MULTI_NUMA=0
[[ -d /sys/devices/system/node/node1 ]] && IS_MULTI_NUMA=1

FULL_MASK=$(build_cpumask "$NCPU")
GLOBAL_SET=0

while IFS= read -r iface; do
    [[ -n "$iface" && -d "/sys/class/net/${iface}/queues" ]] || continue
    rx_queues=("/sys/class/net/${iface}/queues"/rx-*)
    num_rx=${#rx_queues[@]}
    (( num_rx > 0 )) || continue

    target_mask="$FULL_MASK"
    target_cpus="$NCPU"
    if (( IS_MULTI_NUMA == 1 )) && [[ -r "/sys/class/net/${iface}/device/local_cpus" ]]; then
        local_mask=$(tr -d '[:space:]' < "/sys/class/net/${iface}/device/local_cpus" 2>/dev/null || true)
        local_cnt=$(count_mask_bits "$local_mask")
        if (( local_cnt > 1 )); then
            target_mask="$local_mask"
            target_cpus="$local_cnt"
        fi
    fi

    # Skip software RPS when hardware RSS already provides >= 1 RX queue per local CPU.
    if (( num_rx >= target_cpus )); then
        echo "Network RPS skipped on ${iface}: ${num_rx} hardware RX queues already cover ${target_cpus} local CPUs."
        continue
    fi

    # Set global rps_sock_flow_entries (never lower an existing larger value) before per-queue counts.
    if (( GLOBAL_SET == 0 )) && [[ -w /proc/sys/net/core/rps_sock_flow_entries ]]; then
        cur_global=$(cat /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || echo 0)
        if [[ "$cur_global" =~ ^[0-9]+$ ]] && (( cur_global < RFS_GLOBAL )); then
            echo "$RFS_GLOBAL" > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || true
        fi
        GLOBAL_SET=1
    fi

    per_q=4096
    while (( per_q < 65536 && per_q * num_rx < RFS_GLOBAL )); do
        per_q=$((per_q * 2))
    done

    applied=0
    for q in "${rx_queues[@]}"; do
        if [[ -w "${q}/rps_cpus" ]]; then
            echo "$target_mask" > "${q}/rps_cpus" 2>/dev/null && applied=$((applied + 1)) || true
        fi
        if [[ -w "${q}/rps_flow_cnt" ]]; then
            cur_flow=$(cat "${q}/rps_flow_cnt" 2>/dev/null || echo 0)
            if [[ "$cur_flow" =~ ^[0-9]+$ ]] && (( cur_flow < per_q )); then
                echo "$per_q" > "${q}/rps_flow_cnt" 2>/dev/null || true
            fi
        fi
    done

    if (( applied > 0 )); then
        echo "Network RPS/RFS tuned on ${iface}: ${applied}/${num_rx} RX queue(s) -> ${target_cpus} CPUs (mask=${target_mask}, rfs=${RFS_GLOBAL}/${per_q})."
    fi
done < <(collect_wan_ifaces)

exit 0
XUI_RPS_SCRIPT

    if ! mv -f "$rps_tmp" "$rps_script" 2> /dev/null; then
        rm -f "$rps_tmp" 2> /dev/null || true
        return 0
    fi
    chmod 0755 "$rps_script" 2> /dev/null || true

    if [[ "${release:-}" == "alpine" ]]; then
        mkdir -p /etc/local.d 2> /dev/null || true
        cat > /etc/local.d/x-ui-rps.start << 'XUI_RPS_ALPINE' 2> /dev/null || true
#!/bin/sh
/usr/local/bin/x-ui-tune-rps.sh >/dev/null 2>&1 || true
XUI_RPS_ALPINE
        chmod 0755 /etc/local.d/x-ui-rps.start 2> /dev/null || true
        command -v rc-update > /dev/null 2>&1 && rc-update add local default > /dev/null 2>&1 || true
    elif command -v systemctl > /dev/null 2>&1 && [[ -d /etc/systemd/system ]]; then
        cat > /etc/systemd/system/x-ui-rps.service << 'XUI_RPS_UNIT' 2> /dev/null || true
[Unit]
Description=X-UI Adaptive Network RPS/RFS Queue Tuning
After=network-online.target network.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/x-ui-tune-rps.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
XUI_RPS_UNIT
        chmod 0644 /etc/systemd/system/x-ui-rps.service 2> /dev/null || true
        systemctl daemon-reload > /dev/null 2>&1 || true
        systemctl enable x-ui-rps.service > /dev/null 2>&1 || true
    fi

    "$rps_script" || true
    return 0
}

# The hourly IP certificate job runs its own copy of the helpers in /usr/bin/x-ui.
refresh_ip_ssl_job() {
    [[ -f /root/cert/ip/.xui-ip-ssl/renew-v1 ]] || return 0
    grep -Fq 'ip_ssl_refresh_runner()' /usr/bin/x-ui || return 0
    echo -e "${green}Refreshing IP certificate renewal job...${plain}"
    if ! /usr/bin/x-ui refresh-ip-ssl-job; then
        echo -e "${yellow}The IP certificate renewal job could not be refreshed. Issue the certificate again from the SSL menu.${plain}"
    fi
    return 0
}

# The hardened unit makes /usr, /boot, /efi and /etc read-only. The panel's own
# updater is expected to escape that sandbox by running this script through a
# transient systemd-run unit; when systemd-run is unavailable it starts this
# script as a plain child instead, and that child inherits the sandbox and then
# cannot write anything this update needs. Say so once, up front, instead of
# dying partway through with "Failed to download x-ui".
require_writable_update_paths() {
    local dir probe parent_dir
    parent_dir="$(dirname "${xui_folder}")"
    for dir in "$parent_dir" "/usr/bin"; do
        [[ -n "$dir" && -d "$dir" ]] || continue
        probe="${dir}/.x-ui-write-test.$$"
        # A real write test rather than [[ -w ]]: this runs as root, where a
        # permission bit means little and the test only reflects the file mode
        # and the mount flags, not an immutable attribute or a full filesystem.
        if ! : > "$probe" 2> /dev/null; then
            _fail "ERROR: ${dir} is not writable for this process (read-only mount, attribute or full filesystem). The panel's fallback updater cannot run inside the hardened systemd sandbox; update from the panel UI (which uses systemd-run) or run 'x-ui update' in a shell."
        fi
        rm -f "$probe"
    done
}

# Runs before any package or file changes, and again before stopping/replacing
# live files. Explicit Docker images are always refused even with a stale unit;
# init-bearing containers with a real unit remain supported unless XUI_IN_DOCKER=true.
require_service_unit() {
    if [[ "${XUI_IN_DOCKER:-}" == "true" ]]; then
        _fail "ERROR: This panel runs from a container image and cannot be updated in place. Update the image and recreate the container on the host with 'docker compose pull && docker compose up -d', or 'git pull && docker compose up -d --build' if you build it from the repository."
    fi
    local unit="${xui_service}/x-ui.service"
    [[ $release == "alpine" ]] && unit="/etc/init.d/x-ui"
    [[ -f "${unit}" ]] && return 0
    if [[ -f /.dockerenv || -f /run/.containerenv ]]; then
        _fail "ERROR: This panel runs from a container image and cannot be updated in place. Update the image and recreate the container on the host with 'docker compose pull && docker compose up -d', or 'git pull && docker compose up -d --build' if you build it from the repository."
    fi
    _fail "ERROR: x-ui service unit not installed."
}

# Major version of the local systemd, 0 when it cannot be determined. The
# SystemCallFilter=@system-service group only exists from systemd 239 on (other
# @-named groups exist since 231); on older versions an unknown group is not
# ignored safely, the filter stays in force and leaves a whitelist the panel
# cannot run under.
_xui_systemd_major_version() {
    local version=""
    if command -v systemctl > /dev/null 2>&1; then
        version="$(systemctl --version 2>/dev/null | awk 'NR == 1 {print $2}')"
    fi
    if [[ ! "$version" =~ ^[0-9]+$ ]]; then
        echo 0
        return 0
    fi
    echo "$version"
}

# The shipped units list hardening that older systemd does not know: the
# directive is logged and ignored at load time rather than rejected, so the
# panel still starts, only without that protection. Each entry is the systemd
# release that introduced the directive (systemd.exec(5)); everything else in
# the unit predates the oldest systemd install.sh supports (CentOS 7 has 219).
# SystemCallFilter= is listed because the drop-in only writes it from 239 on.
_xui_warn_unsupported_hardening() {
    local version entry missing=""
    version="$(_xui_systemd_major_version)"
    [[ "$version" -gt 0 ]] || return 0
    for entry in RestrictRealtime:231 ReadWritePaths:231 ProtectKernelTunables:232 \
        ProtectKernelModules:232 RestrictNamespaces:233 LockPersonality:235 \
        SystemCallFilter:239 ProtectHostname:242 RestrictSUIDSGID:242 \
        ProtectKernelLogs:244 ProtectClock:245; do
        if [[ "$version" -lt "${entry##*:}" ]]; then
            missing="${missing:+$missing, }${entry%%:*} (${entry##*:})"
        fi
    done
    [[ -n "$missing" ]] || return 0
    echo -e "${yellow}Note: systemd ${version} ignores part of the hardening in x-ui.service; the panel still starts.${plain}"
    echo "      Not applied, needs a newer systemd: ${missing}."
    if [[ "$version" -lt 231 ]]; then
        echo "      The panel's folders stay writable through ReadWriteDirectories=, the alias this script installs."
    fi
    echo "      The rest of the hardening is in force. Upgrade systemd to apply the above."
    return 0
}

# ProtectSystem=full makes /usr, /boot, /efi and /etc read-only. ProtectSystem=
# strict would make the whole hierarchy read-only (only the kernel API
# filesystems stay as they are), and that would break the panel's own use of
# /tmp. The panel's stores are configurable (XUI_DB_FOLDER, XUI_LOG_FOLDER,
# XUI_BIN_FOLDER), and XUI_MAIN_FOLDER is the folder install.sh/update.sh place
# the files in -- the unit's WorkingDirectory on a stock install, and what a
# relative XUI_BIN_FOLDER is resolved against. So a hard-coded list in the unit
# either misses a relocated store -- the panel then cannot write its own SQLite
# database and sits in a Restart=on-failure loop -- or forces the operator to
# edit a file that every install/update overwrites from the release tarball.
# install.sh and update.sh therefore regenerate the drop-in from the folders
# actually in use, and the unit's own ReadWritePaths only carry the
# plain-install defaults. A relocated store means re-running install or update:
# the drop-in is only written here.
_xui_service_write_paths_dropin() {
    # $1 is the env file to resolve the XUI_* folders from; callers pass nothing
    # and get the OS-specific path the unit itself uses.
    local env_file="${1:-}"
    local dropin_dir dropin temp_file
    local db_folder log_folder bin_folder main_folder
    local path line="" whitespace_paths="" seen_paths="" escaped_path

    if [[ -z "$env_file" ]]; then
        env_file="$(xui_env_file_path)"
    fi
    if [[ -r "$env_file" ]]; then
        set -a
        # shellcheck disable=SC1090
        source "$env_file"
        set +a
    fi

    # XUI_* wins over the script's own default: the unit hands that same env
    # file to the panel through EnvironmentFile=, so these are the folders it
    # will actually use.
    main_folder="${XUI_MAIN_FOLDER:-${xui_folder}}"
    db_folder="${XUI_DB_FOLDER:-/etc/x-ui}"
    log_folder="${XUI_LOG_FOLDER:-/var/log/x-ui}"
    # An empty XUI_BIN_FOLDER resolves to "bin" relative to the panel's working
    # directory, which the unit sets to the main folder.
    bin_folder="${XUI_BIN_FOLDER:-bin}"
    if [[ "$bin_folder" != /* ]]; then
        bin_folder="${main_folder%/}/${bin_folder#./}"
    fi

    for path in "$db_folder" "$log_folder" "$bin_folder" "$main_folder"; do
        [[ "$path" == /* ]] || continue
        # ReadWritePaths= is a whitespace-separated list, and a folder whose
        # name contains whitespace cannot be written into it without relying on
        # quoting. A wrong entry makes systemd reject the whole drop-in and the
        # panel would not start, so leave such a folder out and say so instead.
        if [[ "$path" != "${path//[[:space:]]/}" ]]; then
            whitespace_paths="${whitespace_paths:+$whitespace_paths }$path"
            continue
        fi
        case " $seen_paths " in
            *" $path "*) continue ;;
        esac
        seen_paths="${seen_paths}${seen_paths:+ }$path"
        # systemd expands %-specifiers in unit files, so a folder name carrying
        # a literal % has to be written as %%, or the entry stops naming the
        # folder systemd is meant to keep writable.
        escaped_path="${path//%/%%}"
        line="${line} -${escaped_path}"
    done
    if [[ -n "$whitespace_paths" ]]; then
        echo "Warning: these folders contain whitespace and were left out of" >&2
        echo "         10-xui-sandbox.conf: $whitespace_paths" >&2
        echo "         The panel cannot write to them under the unit's sandbox." >&2
    fi
    line="${line# }"
    [[ -n "$line" ]] || return 1

    dropin_dir="${xui_service}/x-ui.service.d"
    dropin="${dropin_dir}/10-xui-sandbox.conf"
    temp_file="${dropin}.tmp.$$"

    mkdir -p "$dropin_dir" || return 1
    cat > "$temp_file" << EOF
# Regenerated by install.sh/update.sh on every install and update: edits here
# are lost, and the list only reflects the XUI_* variables read from
# ${env_file} at that moment. Re-run install/update after moving a store.
# It lists the folders the panel writes to. Put local additions in their own
# drop-in, for example 20-x-ui-local.conf, which nothing here touches.
[Service]
ReadWritePaths=${line}
ReadWriteDirectories=${line}
EOF
    if [[ "$(_xui_systemd_major_version)" -ge 239 ]]; then
        cat >> "$temp_file" << 'EOF'
# @system-service needs systemd >= 239; on older versions the unknown group
# would leave the panel with a filter it cannot start under (x-ui.service.*).
SystemCallFilter=@system-service
SystemCallErrorNumber=EPERM
EOF
    fi
    if [[ ! -s "$temp_file" ]]; then
        rm -f "$temp_file"
        return 1
    fi
    chmod 644 "$temp_file"
    mv -f "$temp_file" "$dropin" || { rm -f "$temp_file"; return 1; }
    if command -v systemctl > /dev/null 2>&1; then
        systemctl daemon-reload > /dev/null 2>&1 || true
    fi
    return 0
}

# Lands a systemd unit file at ${xui_service}/x-ui.service via a temp file +
# atomic mv, so a failed cp/curl or an interrupted mv never leaves a
# truncated unit file at the live path -- systemd would then fail to parse
# it on the next daemon-reload/start. Same pattern already used for
# /usr/bin/x-ui elsewhere in this script. source_is_url picks cp (from a
# file already extracted from the release tarball) vs curl (GitHub fallback).
_install_xui_service_unit() {
    local source="$1"
    local source_is_url="$2"
    local dest="${xui_service}/x-ui.service"
    local temp_file="${dest}.tmp.$$"

    rm -f "$temp_file"
    if [[ "$source_is_url" == "true" ]]; then
        "${curl_cmd[@]}" -fLRo "$temp_file" "$source" > /dev/null 2>&1
    else
        cp -f "$source" "$temp_file" > /dev/null 2>&1
    fi
    if [[ $? -ne 0 ]]; then
        rm -f "$temp_file"
        return 1
    fi
    if [[ ! -s "$temp_file" ]]; then
        rm -f "$temp_file"
        return 1
    fi
    mv -f "$temp_file" "$dest"
    if [[ $? -ne 0 ]]; then
        rm -f "$temp_file"
        return 1
    fi
    if ! _xui_service_write_paths_dropin; then
        echo -e "${yellow}Warning: could not refresh ${xui_service}/x-ui.service.d/10-xui-sandbox.conf.${plain}"
        echo -e "${yellow}If XUI_DB_FOLDER or XUI_LOG_FOLDER points outside /etc/x-ui and /var/log/x-ui, the panel may not be able to write to it under ProtectSystem=full.${plain}"
    fi
    _xui_warn_unsupported_hardening
    return 0
}

# Older tags predate some of these files (x-ui.rc arrived in v2.8.4). Serving
# main's copy against an old binary is the mismatch this pinning exists to
# prevent, so probe before the old install is removed and refuse the tag.
require_repo_files() {
    local ref="$1" name status
    shift
    [[ "${ref}" == "main" ]] && return 0
    for name in "$@"; do
        status=$("${curl_cmd[@]}" -sIL --retry 3 --connect-timeout 15 -o /dev/null -w '%{http_code}' "https://raw.githubusercontent.com/MaNixBlacks/x-ui/${ref}/${name}")
        if [[ "${status}" != "200" ]]; then
            _fail "ERROR: ${name} is not available for ${ref} (HTTP ${status}). Update to a release that ships it, or to 'dev-latest'. The current installation is untouched."
        fi
    done
}

# Legacy pinned releases may genuinely lack a checksum. Bound the numeric
# components before bash arithmetic to avoid accepting overflowing tags.
is_legacy_checksum_tag() {
    [[ "$1" =~ ^v?([0-9]{1,6})\.([0-9]{1,6})(\.[0-9]{1,6})?([.-][0-9A-Za-z.-]+)?$ ]] &&
        (( 10#${BASH_REMATCH[1]} < 3 || (10#${BASH_REMATCH[1]} == 3 && 10#${BASH_REMATCH[2]} < 8) ))
}

verify_release_checksum() {
    local url="$1" file="$2" tag="${3:-}" sums="$2.sha256" code expected actual curl_rc=0
    rm -f "${sums}"
    code=$("${curl_cmd[@]}" -sL --retry 3 --retry-delay 3 --connect-timeout 15 --max-time 60 -o "${sums}" -w '%{http_code}' "${url}.sha256") || curl_rc=$?
    if [[ "${code}" == "200" ]] && { [[ "$curl_rc" -eq 0 ]] || [[ -s "${sums}" ]]; }; then
        expected=$(awk 'NR == 1 {print $1}' "${sums}")
        actual=$(sha256sum "${file}" | awk '{print $1}')
        if [[ ! "${expected}" =~ ^[0-9a-f]{64}$ || "${expected}" != "${actual}" ]]; then
            rm -f "${sums}" "${file}"
            echo -e "${red}Checksum mismatch for $(basename "${file}"): expected ${expected:-<none>}, got ${actual}${plain}"
            return 1
        fi
        if [[ "$curl_rc" -eq 0 ]]; then
            rm -f "${sums}"
            echo -e "${green}Checksum verified: ${actual}${plain}"
            return 0
        fi
    fi
    rm -f "${sums}"
    if [[ "$curl_rc" -eq 0 && "${code}" == "404" ]] && is_legacy_checksum_tag "${tag}"; then
        echo -e "${yellow}No checksum published for legacy release ${tag} (pre-v3.8.0), skipping verification${plain}"
        return 0
    fi
    if [[ "${XUI_ALLOW_UNVERIFIED_UPDATE:-}" == "true" ]]; then
        echo -e "${yellow}Could not verify checksum for $(basename "${file}") (HTTP ${code}, curl exit ${curl_rc}); proceeding because XUI_ALLOW_UNVERIFIED_UPDATE=true${plain}"
        return 0
    fi
    rm -f "${file}"
    echo -e "${red}Failed to verify checksum for $(basename "${file}") (HTTP ${code}, curl exit ${curl_rc}). Set XUI_ALLOW_UNVERIFIED_UPDATE=true to override.${plain}"
    return 1
}

update_x-ui() {
    local parent_dir
    parent_dir="$(dirname "${xui_folder}")"
    cd "${parent_dir}" || _fail "ERROR: Cannot enter parent directory ${parent_dir}"

    if [ -f "${xui_folder}/x-ui" ]; then
        current_xui_version=$("${xui_folder}/x-ui" -v)
        echo -e "${green}Current x-ui version: ${current_xui_version}${plain}"
    else
        _fail "ERROR: Current x-ui version: unknown"
    fi

    echo -e "${green}Downloading new x-ui version...${plain}"

    # XUI_UPDATE_TAG lets the panel target a specific release tag (e.g. the
    # rolling dev-latest pre-release). Empty keeps the default latest-stable flow.
    local requested_tag="latest"
    if [[ -n "${XUI_UPDATE_TAG:-}" ]]; then
        tag_version="${XUI_UPDATE_TAG}"
        requested_tag="${XUI_UPDATE_TAG}"
        echo -e "${green}Using update tag: ${tag_version}${plain}"
    else
        local latest_url
        latest_url=$("${curl_cmd[@]}" -sSLI -o /dev/null -w '%{url_effective}' --retry 5 --retry-delay 3 --connect-timeout 15 --max-time 60 "https://github.com/MaNixBlacks/x-ui/releases/latest" 2> /dev/null)
        tag_version=${latest_url##*/tag/}
        if [[ "$tag_version" == "$latest_url" || -z "$tag_version" || "$tag_version" == "latest" ]]; then
            tag_version=$("${curl_cmd[@]}" -Ls "https://api.github.com/repos/MaNixBlacks/x-ui/releases/latest" 2> /dev/null | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p')
        fi
        if [[ -z "$tag_version" ]]; then
            _fail "ERROR: Failed to fetch x-ui version, it may be due to GitHub API restrictions, please try it later"
        fi
        if [[ ! "$tag_version" =~ ^v?[0-9]{1,6}\.[0-9]{1,6}(\.[0-9]{1,6})?([.-][0-9A-Za-z.-]+)?$ ]]; then
            _fail "ERROR: GitHub API returned an unexpected x-ui version: ${tag_version}"
        fi
    fi
    echo -e "Got x-ui latest version: ${tag_version}, beginning the installation..."
    # x-ui.rc and the unit files must come from the binary's own release; only the
    # rolling dev build tracks main. x-ui.sh ships in the archive and needs no GitHub check.
    script_ref="${tag_version}"
    if [[ "${tag_version}" == "dev-latest" ]]; then
        script_ref="main"
    fi
    # The unit files are only fetched when the release tarball lacks them, so
    # they are checked at that point instead of here.
    [[ $release == "alpine" ]] && require_repo_files "${script_ref}" "x-ui.rc"
    stage_dir="$(mktemp -d "${parent_dir}/.x-ui-update-stage.XXXXXX")" || _fail "ERROR: Failed to create staging directory in ${parent_dir}"
    local dl_arch release_url
    dl_arch="$(release_arch)"
    archive="${stage_dir}/x-ui-linux-${dl_arch}.tar.gz"
    release_url="https://github.com/MaNixBlacks/x-ui/releases/download/${tag_version}/x-ui-linux-${dl_arch}.tar.gz"
    echo -e "Selected release package architecture: ${dl_arch}"
    if ! "${curl_cmd[@]}" -fLRo "${archive}" "${release_url}" 2> /dev/null; then
        if [[ "${dl_arch}" != "$(arch)" ]]; then
            echo -e "${yellow}Optimized ${dl_arch} package unavailable for ${tag_version}; falling back to $(arch)...${plain}"
            dl_arch="$(arch)"
            archive="${stage_dir}/x-ui-linux-${dl_arch}.tar.gz"
            release_url="https://github.com/MaNixBlacks/x-ui/releases/download/${tag_version}/x-ui-linux-${dl_arch}.tar.gz"
            "${curl_cmd[@]}" -fLRo "${archive}" "${release_url}" 2> /dev/null || _fail "ERROR: Failed to download x-ui, please be sure that your server can access GitHub"
        else
            _fail "ERROR: Failed to download x-ui, please be sure that your server can access GitHub"
        fi
    fi
    if [[ ! -s "${archive}" ]]; then
        _fail "ERROR: Downloaded x-ui release archive is empty, please be sure that your server can access GitHub"
    fi
    verify_release_checksum "${release_url}" "${archive}" "${requested_tag}" || _fail "ERROR: Release checksum verification failed. The current installation is untouched."

    # Extract and verify the release archive in staging BEFORE stopping or
    # modifying the live installation, so corrupt downloads never brick the panel.
    echo -e "${green}Verifying new x-ui release archive...${plain}"
    if ! tar -xzf "${archive}" -C "${stage_dir}" > /dev/null 2>&1; then
        _fail "ERROR: Failed to extract the x-ui release archive. The current installation is untouched."
    fi
    rm -f "${archive}"
    if [[ -L "${stage_dir}/x-ui" || ! -d "${stage_dir}/x-ui" ]] ||
        ! is_nonempty_regular_file "${stage_dir}/x-ui/x-ui" ||
        ! is_nonempty_regular_file "${stage_dir}/x-ui/x-ui.sh"; then
        _fail "ERROR: Extracted release must contain a real x-ui directory and nonempty regular x-ui and x-ui.sh files. The current installation is untouched."
    fi

    # Download everything before x-ui stops, because its Xray and any panel egress bridge
    # stop with it. Alpine's init script is the only file the archive lacks.
    if [[ $release == "alpine" ]]; then
        echo -e "${green}Downloading startup unit x-ui.rc...${plain}"
        xui_rc_temp="/etc/init.d/x-ui.tmp.$$"
        rm -f "${xui_rc_temp}"
        "${curl_cmd[@]}" -fLRo "${xui_rc_temp}" "https://raw.githubusercontent.com/MaNixBlacks/x-ui/${script_ref}/x-ui.rc" > /dev/null 2>&1
        if [[ $? -ne 0 ]]; then
            _fail "ERROR: Failed to download startup unit x-ui.rc, please be sure that your server can access GitHub"
        fi
        if [[ ! -s "${xui_rc_temp}" ]]; then
            _fail "ERROR: Downloaded startup unit x-ui.rc is empty, please be sure that your server can access GitHub"
        fi
    fi

    if [[ -e "${xui_folder}/" ]]; then
        require_service_unit
        echo -e "${green}Stopping x-ui...${plain}"
        # Keep the stopped, disabled unit in place so an update can be retried
        # if migration fails before the replacement unit is installed.
        if [[ $release == "alpine" ]]; then
            rc-service x-ui stop > /dev/null 2>&1
            rc-update del x-ui > /dev/null 2>&1
        else
            systemctl stop x-ui > /dev/null 2>&1
            systemctl disable x-ui > /dev/null 2>&1
        fi
        # Kill any leftover mtg (MTProto) sidecars. x-ui runs them outside its own
        # lifecycle, so on Linux a stale one can survive the stop and keep holding
        # an inbound port with an outdated secret, silently breaking new clients.
        # The new panel respawns a clean mtg per inbound on next start.
        pkill -f 'mtg-linux-[^ ]* run ' > /dev/null 2>&1 || true
        pkill -f 'tuic-server.*-c .*bin/tuic/tuic_[0-9]+\.json' > /dev/null 2>&1 || true
        echo -e "${green}Removing old x-ui version...${plain}"
        local template
        for template in x-ui.service x-ui.service.debian x-ui.service.arch x-ui.service.rhel; do
            if [[ ! "${xui_folder}/${template}" -ef "${xui_service}/x-ui.service" ]]; then
                rm -f "${xui_folder}/${template}" > /dev/null 2>&1
            fi
        done
        rm -f "${xui_folder}/x-ui" > /dev/null 2>&1
        rm -f "${xui_folder}/x-ui.sh" > /dev/null 2>&1
        echo -e "${green}Removing old mtg version...${plain}"
        rm -f "${xui_folder}/bin/mtg-linux-$(arch)" > /dev/null 2>&1
        echo -e "${green}Removing old xray version...${plain}"
        rm -f "${xui_folder}/bin/xray-linux-$(arch)" > /dev/null 2>&1
        echo -e "${green}Removing old README and LICENSE file...${plain}"
        rm -f "${xui_folder}/bin/README.md" > /dev/null 2>&1
        rm -f "${xui_folder}/bin/LICENSE" > /dev/null 2>&1
        rm -f "${xui_folder}/bin/tuic-server" > /dev/null 2>&1
        rm -rf "${xui_folder}/bin/tuic" > /dev/null 2>&1
    else
        _fail "ERROR: x-ui not installed."
    fi

    echo -e "${green}Installing new x-ui version...${plain}"
    # Tar replaces colliding entries (including running binaries and symlinks).
    # pipefail catches an archive producer failure as well as extraction failure.
    if ! (set -o pipefail; tar -cf - -C "${stage_dir}/x-ui" . | tar -xf - -C "${xui_folder}"); then
        _fail "ERROR: Failed to apply staged x-ui files into ${xui_folder}"
    fi
    cd "${xui_folder}" || _fail "ERROR: Failed to enter ${xui_folder}"
    if ! is_nonempty_regular_file x-ui || ! is_nonempty_regular_file x-ui.sh; then
        _fail "ERROR: Installed x-ui binary or x-ui.sh is invalid in ${xui_folder}"
    fi
    chmod +x x-ui > /dev/null 2>&1

    # Check the system's architecture and rename the file accordingly.
    # The panel binary maps GOARCH=arm to "arm32" (internal/xray/process.go),
    # so the Xray binary must be named xray-linux-arm32; mtg keeps plain "arm".
    if [[ $(arch) == "armv5" || $(arch) == "armv6" || $(arch) == "armv7" ]]; then
        mv bin/xray-linux-$(arch) bin/xray-linux-arm32 > /dev/null 2>&1
        chmod +x bin/xray-linux-arm32 > /dev/null 2>&1
        if [[ -f bin/mtg-linux-$(arch) ]]; then
            mv bin/mtg-linux-$(arch) bin/mtg-linux-arm > /dev/null 2>&1
            chmod +x bin/mtg-linux-arm > /dev/null 2>&1
        fi
    fi

    chmod +x x-ui bin/xray-linux-$(arch) > /dev/null 2>&1
    if [[ -f bin/mtg-linux-arm ]]; then
        chmod +x bin/mtg-linux-arm > /dev/null 2>&1
    elif [[ -f bin/mtg-linux-$(arch) ]]; then
        chmod +x bin/mtg-linux-$(arch) > /dev/null 2>&1
    fi

    # The archive's x-ui.sh is built from the same commit as the binary.
    echo -e "${green}Installing x-ui.sh script...${plain}"
    xui_script_temp="/usr/bin/x-ui-temp.$$"
    if ! cp -f x-ui.sh "${xui_script_temp}" || ! mv -f "${xui_script_temp}" /usr/bin/x-ui; then
        rm -f "${xui_script_temp}"
        _fail "ERROR: Failed to install x-ui.sh script"
    fi

    xui_script_temp=""
    chmod +x "${xui_folder}/x-ui.sh" > /dev/null 2>&1
    chmod +x /usr/bin/x-ui > /dev/null 2>&1
    mkdir -p /var/log/x-ui > /dev/null 2>&1

    echo -e "${green}Changing owner...${plain}"
    chown -R root:root ${xui_folder} > /dev/null 2>&1

    if [[ -f /usr/local/libexec/3x-ui-pg-maintenance ]]; then
        echo -e "${green}Refreshing PostgreSQL maintenance runner...${plain}"
        if install -m 0755 -o root -g root "${xui_folder}/x-ui" /usr/local/libexec/3x-ui-pg-maintenance.new; then
            mv -f /usr/local/libexec/3x-ui-pg-maintenance.new /usr/local/libexec/3x-ui-pg-maintenance
        else
            rm -f /usr/local/libexec/3x-ui-pg-maintenance.new
            _fail "ERROR: Failed to refresh PostgreSQL maintenance runner"
        fi
    fi

    if [ -f "${xui_folder}/bin/config.json" ]; then
        echo -e "${green}Changing on config file permissions...${plain}"
        chmod 640 ${xui_folder}/bin/config.json > /dev/null 2>&1
    fi

    # Ensure PostgreSQL is configured (automatically migrating legacy SQLite installs
    # with timestamped backup and rollback protection on failure).
    ensure_postgres_and_migrate_sqlite

    # Finish the schema/data migrations (including partial indexes & blobless strip) before start.
    echo -e "${green}Migrating database...${plain}"
    if ! run_xui_migrate; then
        if [[ $release == "alpine" ]]; then
            rm -f "${xui_rc_temp}"
        fi
        _fail "ERROR: Database migration failed; x-ui was not started. Fix the migration error and rerun the update."
    fi
    setup_fail2ban
    setup_network_rps
    refresh_ip_ssl_job

    if [[ $release == "alpine" ]]; then
        echo -e "${green}Installing startup unit x-ui.rc...${plain}"
        mv -f "${xui_rc_temp}" /etc/init.d/x-ui
        if [[ $? -ne 0 ]]; then
            rm -f "${xui_rc_temp}"
            _fail "ERROR: Failed to install startup unit x-ui.rc"
        fi
        xui_rc_temp=""
        chmod +x /etc/init.d/x-ui > /dev/null 2>&1
        chown root:root /etc/init.d/x-ui > /dev/null 2>&1
        rc-update add x-ui > /dev/null 2>&1
        rc-service x-ui start > /dev/null 2>&1
    else
        if [ -f "x-ui.service" ]; then
            echo -e "${green}Installing systemd unit...${plain}"
            if ! _install_xui_service_unit "x-ui.service" "false"; then
                echo -e "${red}Failed to copy x-ui.service${plain}"
                exit 1
            fi
        else
            service_installed=false
            case "${release}" in
                ubuntu | debian | armbian)
                    if [ -f "x-ui.service.debian" ]; then
                        echo -e "${green}Installing debian-like systemd unit...${plain}"
                        if _install_xui_service_unit "x-ui.service.debian" "false"; then
                            service_installed=true
                        fi
                    fi
                    ;;
                arch | manjaro | parch)
                    if [ -f "x-ui.service.arch" ]; then
                        echo -e "${green}Installing arch-like systemd unit...${plain}"
                        if _install_xui_service_unit "x-ui.service.arch" "false"; then
                            service_installed=true
                        fi
                    fi
                    ;;
                *)
                    if [ -f "x-ui.service.rhel" ]; then
                        echo -e "${green}Installing rhel-like systemd unit...${plain}"
                        if _install_xui_service_unit "x-ui.service.rhel" "false"; then
                            service_installed=true
                        fi
                    fi
                    ;;
            esac

            # If service file not found in tar.gz, download from GitHub
            if [ "$service_installed" = false ]; then
                echo -e "${yellow}Service files not found in tar.gz, downloading from GitHub...${plain}"
                case "${release}" in
                    ubuntu | debian | armbian)
                        service_unit_url="https://raw.githubusercontent.com/MaNixBlacks/x-ui/${script_ref}/x-ui.service.debian"
                        ;;
                    arch | manjaro | parch)
                        service_unit_url="https://raw.githubusercontent.com/MaNixBlacks/x-ui/${script_ref}/x-ui.service.arch"
                        ;;
                    *)
                        service_unit_url="https://raw.githubusercontent.com/MaNixBlacks/x-ui/${script_ref}/x-ui.service.rhel"
                        ;;
                esac

                if ! _install_xui_service_unit "$service_unit_url" "true"; then
                    echo -e "${red}Failed to install x-ui.service from GitHub (${script_ref}) -- the release tarball did not ship one either${plain}"
                    exit 1
                fi
            fi
        fi
        chown root:root ${xui_service}/x-ui.service > /dev/null 2>&1
        chmod 644 ${xui_service}/x-ui.service > /dev/null 2>&1
        systemctl daemon-reload > /dev/null 2>&1
        systemctl enable x-ui > /dev/null 2>&1
        systemctl start x-ui > /dev/null 2>&1
    fi

    config_after_update

    echo -e "${green}x-ui ${tag_version}${plain} updating finished, it is running now..."
    echo -e ""
    echo -e "┌───────────────────────────────────────────────────────┐
│  ${blue}x-ui control menu usages (subcommands):${plain}              │
│                                                       │
│  ${blue}x-ui${plain}              - Admin Management Script          │
│  ${blue}x-ui start${plain}        - Start                            │
│  ${blue}x-ui stop${plain}         - Stop                             │
│  ${blue}x-ui restart${plain}      - Restart                          │
│  ${blue}x-ui status${plain}       - Current Status                   │
│  ${blue}x-ui settings${plain}     - Current Settings                 │
│  ${blue}x-ui enable${plain}       - Enable Autostart on OS Startup   │
│  ${blue}x-ui disable${plain}      - Disable Autostart on OS Startup  │
│  ${blue}x-ui log${plain}          - Check logs                       │
│  ${blue}x-ui banlog${plain}       - Check Fail2ban ban logs          │
│  ${blue}x-ui update${plain}       - Update                           │
│  ${blue}x-ui legacy${plain}       - Legacy version                   │
│  ${blue}x-ui install${plain}      - Install                          │
│  ${blue}x-ui uninstall${plain}    - Uninstall                        │
└───────────────────────────────────────────────────────┘"
}

echo -e "${green}Running...${plain}"
prepare_update_environment
require_service_unit
require_writable_update_paths
install_base
update_x-ui $1
