#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
blue='\033[0;34m'
yellow='\033[0;33m'
plain='\033[0m'

xui_folder="${XUI_MAIN_FOLDER:=/usr/local/x-ui}"
xui_service="${XUI_SERVICE:=/etc/systemd/system}"

# check root
[[ $EUID -ne 0 ]] && echo -e "${red}Fatal error: ${plain} Please run this script with root privilege \n " && exit 1

# Check OS and set release variable
if [[ -f /etc/os-release ]]; then
    source /etc/os-release
    release=$ID
elif [[ -f /usr/lib/os-release ]]; then
    source /usr/lib/os-release
    release=$ID
else
    echo "Failed to check the system OS, please contact the author!" >&2
    exit 1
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
        *) echo -e "${green}Unsupported CPU architecture! ${plain}" && rm -f "$(realpath "$0")" && exit 1 ;;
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

# Non-interactive mode: triggered explicitly via XUI_NONINTERACTIVE=1, or
# implicitly when stdin is not a TTY (e.g. `curl ... | bash`, cloud-init).
# In this mode every prompt below is replaced by an env var or a sane default.
if [[ "${XUI_NONINTERACTIVE:-0}" == "1" ]] || [[ ! -t 0 ]]; then
    NONINTERACTIVE=1
else
    NONINTERACTIVE=0
fi
export NONINTERACTIVE

# Simple helpers
is_ipv4() {
    [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] && return 0 || return 1
}
# BEGIN GENERATED IP SSL HELPERS
# shellcheck shell=bash
# Shared IP-certificate helpers, embedded into both standalone entry points.
# Keep this file free of top-level work and optional runtime dependencies.

ip_ssl_ipv4() {
    local value="$1" octet
    local -a octets
    [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
    IFS=. read -r -a octets <<< "$value"
    for octet in "${octets[@]}"; do
        [[ "$octet" =~ ^(0|[1-9][0-9]{0,2})$ ]] && ((10#$octet <= 255)) || return 1
    done
}

ip_ssl_expand_ipv6() {
    local value="$1" prefix tail group count missing i
    local -a octets left=() right=() groups=()
    if [[ "$value" == *.* ]]; then
        tail="${value##*:}"
        ip_ssl_ipv4 "$tail" || return 1
        [[ "$value" == *:* ]] || return 1
        IFS=. read -r -a octets <<< "$tail"
        printf -v tail '%x:%x' "$((10#${octets[0]} * 256 + 10#${octets[1]}))" "$((10#${octets[2]} * 256 + 10#${octets[3]}))"
        value="${value%:*}:$tail"
    fi
    [[ "$value" =~ ^[[:xdigit:]:]+$ && "$value" != *:::* ]] || return 1
    [[ "$value" != :* || "$value" == ::* ]] || return 1
    [[ "$value" != *: || "$value" == *:: ]] || return 1
    if [[ "$value" == *::* ]]; then
        prefix="${value%%::*}"
        tail="${value#*::}"
        [[ "$tail" != *::* ]] || return 1
        [[ -z "$prefix" ]] || IFS=: read -r -a left <<< "$prefix"
        [[ -z "$tail" ]] || IFS=: read -r -a right <<< "$tail"
        count=$((${#left[@]} + ${#right[@]}))
        ((count < 8)) || return 1
        missing=$((8 - count))
        groups=("${left[@]}")
        for ((i = 0; i < missing; i++)); do groups+=(0); done
        groups+=("${right[@]}")
    else
        [[ "$value" != :* && "$value" != *: ]] || return 1
        IFS=: read -r -a groups <<< "$value"
        ((${#groups[@]} == 8)) || return 1
    fi
    for group in "${groups[@]}"; do
        [[ "$group" =~ ^[[:xdigit:]]{1,4}$ ]] || return 1
    done
    for ((i = 0; i < 8; i++)); do
        ((i == 0)) || printf ':'
        printf '%04x' "$((16#${groups[i]}))"
    done
    printf '\n'
}

is_ipv6() { ip_ssl_expand_ipv6 "$1" > /dev/null; }

ip_ssl_public_ipv6() {
    local expanded first second
    expanded=$(ip_ssl_expand_ipv6 "$1") || return 1
    first="${expanded%%:*}"
    second="${expanded#*:}"; second="${second%%:*}"
    ((16#$first >= 0x2000 && 16#$first <= 0x3fff)) || return 1
    # Exclude protocol assignments, documentation and deprecated 6to4 space.
    [[ "$first" != 2002 ]] || return 1
    [[ "$first:$second" != 2001:0db8 ]] || return 1
    [[ "$first" != 2001 ]] || ((16#$second >= 0x0200)) || return 1
    [[ "$first" != 3fff ]] || ((16#$second >= 0x1000)) || return 1
}

ip_ssl_detect_ipv6() {
    command -v ip > /dev/null 2>&1 || return 0
    local source preferred='' line cidr address expanded label rank i
    local -a fields stable=() privacy=() chosen=()
    local -A seen=()
    # This consults the kernel route table; it sends no packet to the target.
    source=$(ip -6 route get 2606:4700:4700::1111 2> /dev/null | awk '{for(i=1;i<NF;i++)if($i=="src"){print $(i+1);exit}}') || source=''
    if [[ -n "$source" ]]; then preferred=$(ip_ssl_expand_ipv6 "$source") || preferred=''; fi
    while IFS= read -r line; do
        [[ " $line " == *' scope global '* ]] || continue
        case " $line " in
            *' tentative '*|*' optimistic '*|*' deprecated '*|*' dadfailed '*|*' detached '*|*' preferred_lft 0sec '*) continue ;;
        esac
        IFS=' ' read -r -a fields <<< "$line"
        cidr=''
        for ((i=0; i+1<${#fields[@]}; i++)); do
            if [[ "${fields[i]}" == inet6 ]]; then cidr="${fields[i+1]}"; break; fi
        done
        [[ "$cidr" =~ ^([^/]+)/([0-9]{1,3})$ ]] || continue
        ((10#${BASH_REMATCH[2]} <= 128)) || continue
        address="${BASH_REMATCH[1]}"
        ip_ssl_public_ipv6 "$address" || continue
        expanded=$(ip_ssl_expand_ipv6 "$address") || continue
        if [[ -n "${seen[$expanded]:-}" ]]; then
            [[ "${seen[$expanded]}" == temporary && " $line " != *' temporary '* ]] || continue
        fi
        label=stable; rank=1
        if [[ "$expanded" == "$preferred" ]]; then label='default route'; rank=0; fi
        if [[ " $line " == *' temporary '* ]]; then
            seen[$expanded]=temporary
            privacy+=("$rank"$'\t'"$address"$'\t'"temporary")
        else
            seen[$expanded]=stable
            stable+=("$rank"$'\t'"$address"$'\t'"$label")
        fi
    done < <(ip -o -6 addr show up scope global 2> /dev/null || true)
    if ((${#stable[@]})); then chosen=("${stable[@]}"); else chosen=("${privacy[@]}"); fi
    ((${#chosen[@]})) || return 0
    printf '%s\n' "${chosen[@]}" | LC_ALL=C sort -t $'\t' -k1,1n -k2,2 | cut -f2-
}

ip_ssl_select_ipv6() {
    local interactive="$1" configured="${2:-}" row address answer selection i
    local -a candidates=() labels=()
    if [[ -n "$configured" ]]; then
        if ! ip_ssl_public_ipv6 "$configured"; then
            printf 'Invalid public IPv6 in XUI_SSL_IPV6: %s\n' "$configured" >&2
            return 1
        fi
        printf '%s\n' "$configured"
        return 0
    fi
    [[ "$interactive" == 1 ]] || return 0
    printf 'Detecting public IPv6 addresses...\n' >&2
    while IFS=$'\t' read -r address row; do
        [[ -n "$address" ]] || continue
        candidates+=("$address"); labels+=("$row")
    done < <(ip_ssl_detect_ipv6)
    address=''
    if ((${#candidates[@]} == 1)); then
        address="${candidates[0]}"
        printf '\nDetected IPv6 (%s):\n%s\n' "${labels[0]}" "$address" >&2
    elif ((${#candidates[@]} > 1)); then
        printf '\nDetected IPv6 candidates:\n' >&2
        for ((i=0;i<${#candidates[@]};i++)); do printf '%d) %s (%s)\n' "$((i+1))" "${candidates[i]}" "${labels[i]}" >&2; done
        while true; do
            printf 'Choose a number, m for manual entry, or Enter to skip: ' >&2
            IFS= read -r selection || selection=''
            [[ -n "$selection" ]] || return 0
            [[ "$selection" != m && "$selection" != M ]] || break
            if [[ "$selection" =~ ^[0-9]{1,5}$ ]] && ((10#$selection >= 1 && 10#$selection <= ${#candidates[@]})); then
                address="${candidates[10#$selection-1]}"; break
            fi
            printf 'Invalid selection.\n' >&2
        done
    else
        printf 'No suitable public IPv6 address was detected.\n' >&2
    fi
    if [[ -n "$address" ]]; then
        if [[ "${labels[*]}" == *temporary* ]]; then
            printf 'Temporary IPv6 addresses can change; renewal requires this address to remain reachable.\n' >&2
        fi
        while true; do
            printf 'Include %s in the SSL certificate? [y/N]: ' "$address" >&2
            IFS= read -r answer || answer=''
            case "$answer" in
                y|Y) printf '%s\n' "$address"; return 0 ;;
                n|N|'') break ;;
                *) printf 'Please answer y or n.\n' >&2 ;;
            esac
        done
    fi
    while true; do
        printf 'Enter a public IPv6 address manually or press Enter to skip: ' >&2
        IFS= read -r address || address=''
        address="${address#"${address%%[![:space:]]*}"}"
        address="${address%"${address##*[![:space:]]}"}"
        [[ -n "$address" ]] || return 0
        if ip_ssl_public_ipv6 "$address"; then printf '%s\n' "$address"; return 0; fi
        printf 'Invalid public IPv6 address. Enter one address, without a subnet or zone ID.\n' >&2
    done
}

ip_ssl_dual_stack_probe() (
    local port="$1" probe_dir pid4='' pid6='' attempt body4 body6 serve
    local marker="xui-acme-$$-$RANDOM"
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || return 1
    command -v socat > /dev/null 2>&1 && command -v curl > /dev/null 2>&1 || return 1
    probe_dir=$(mktemp -d) || return 1
    trap '[[ -z "$pid4" ]] || { kill "$pid4" 2>/dev/null || true; wait "$pid4" 2>/dev/null || true; }; [[ -z "$pid6" ]] || { kill "$pid6" 2>/dev/null || true; wait "$pid6" 2>/dev/null || true; }; rm -rf -- "$probe_dir"' EXIT
    serve="sleep 0.1; echo 'HTTP/1.0 200 OK'; echo 'Content-Length\: ${#marker}'; echo ''; printf '%s' '$marker'"
    socat "TCP4-LISTEN:$port,crlf,reuseaddr,fork" "SYSTEM:$serve" > /dev/null 2>"$probe_dir/v4.log" &
    pid4=$!
    socat "TCP6-LISTEN:$port,crlf,reuseaddr,fork,ipv6only=1" "SYSTEM:$serve" > /dev/null 2>"$probe_dir/v6.log" &
    pid6=$!
    for ((attempt=0;attempt<10;attempt++)); do
        body4=$(curl --noproxy '*' -4 --silent --fail --connect-timeout 1 --max-time 2 "http://127.0.0.1:$port/" 2> /dev/null) || body4=''
        body6=$(curl --noproxy '*' -6 --silent --fail -g --connect-timeout 1 --max-time 2 "http://[::1]:$port/" 2> /dev/null) || body6=''
        [[ "$body4" != "$marker" || "$body6" != "$marker" ]] || return 0
        if ! kill -0 "$pid4" 2> /dev/null || ! kill -0 "$pid6" 2> /dev/null; then break; fi
        sleep 0.1
    done
    return 1
)

ip_ssl_prepare_listener() {
    local acme="$1" port="$2" ipv6="${3:-}" line version='' major minor patch
    IP_SSL_LISTEN_ARGS=(--listen-v4)
    [[ -n "$ipv6" ]] || return 0
    while IFS= read -r line; do
        if [[ "$line" =~ ^v?([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})($|[^0-9]) ]]; then
            major="${BASH_REMATCH[1]}"; minor="${BASH_REMATCH[2]}"; patch="${BASH_REMATCH[3]}"
            if ((10#$major > 3 || (10#$major == 3 && (10#$minor > 1 || (10#$minor == 1 && 10#$patch >= 5))))); then version=1; fi
            break
        fi
    done < <("$acme" --version 2> /dev/null)
    if [[ -z "$version" ]]; then
        printf 'Dual-stack IP certificates require acme.sh 3.1.5 or newer. Upgrade acme.sh and retry; the confirmed IPv6 was not omitted.\n' >&2
        return 1
    fi
    if ! ip_ssl_dual_stack_probe "$port"; then
        printf 'Cannot serve HTTP-01 over both IPv4 and IPv6 on port %s. Check socat, IPv6 support and port conflicts. No certificate request was sent.\n' "$port" >&2
        return 1
    fi
    # Consumed as an array by the standalone installer and menu entry points.
    # shellcheck disable=SC2034
    IP_SSL_LISTEN_ARGS=(--listen-v4 --listen-v6)
}

ip_ssl_shell_quote() {
    local value="$1"
    value="${value//\'/\'\\\'\'}"
    printf "'%s'" "$value"
}

ip_ssl_enable_openrc_cron() {
    [[ "$1" == alpine ]] || return 0
    if rc-service crond status >/dev/null 2>&1; then return 0; fi
    if ! rc-update add dcron default || ! rc-service dcron start; then
        printf 'Could not enable the OpenRC cron service for IP certificate renewal.\n' >&2
        return 1
    fi
}

# The public paths always resolve through one generation pointer after migration.
ip_ssl_link() {
    # Stage beside current so uutils mv sees both relative links as directories.
    local staged="$1/pending-link" target="$2" link="$3"
    [[ ! -d "$link" || -L "$link" ]] || return 1
    rm -f -- "$staged" &&
        ln -s -- "$target" "$staged" &&
        mv -Tf -- "$staged" "$link"
}

ip_ssl_lock() {
    local dir="$1" state="$1/.xui-ip-ssl"
    command -v flock >/dev/null || { printf 'IP certificates require flock. Install it and retry.\n' >&2; return 1; }
    umask 077
    mkdir -p -- "$dir" || return 1
    [[ -d "$dir" && ! -L "$dir" && -O "$dir" ]] || return 1
    chmod go-w -- "$dir" || return 1
    [[ ! -L "$state" ]] && mkdir -p -- "$state" && [[ -O "$state" ]] && chmod 700 -- "$state" || return 1
    exec 9>>"$state/lock" || return 1
    flock -x 9
}

# An old cron can have sourced a legacy config already. Check on both sides
# of retiring its entries. Managed renewals always take the destination lock.
ip_ssl_legacy_busy() {
    local acme="$1" cmdline arg found action
    for cmdline in /proc/[0-9]*/cmdline; do
        [[ -r "$cmdline" ]] || continue
        found=0 action=0
        {
            while IFS= read -r -d '' arg; do
                if [[ "$arg" == "$acme" ]]; then
                    found=1
                elif ((found)); then
                    case "$arg" in
                        --cron|--renew|--renew-all|--renewAll|--renewall|--issue|--install-cert|--installcert|--deploy) action=1 ;;
                    esac
                fi
            done
        } < "$cmdline" 2>/dev/null || continue
        if ((found && action)); then return 0; fi
    done
    return 1
}

ip_ssl_retire_legacy() {
    local state="$1" acme="$2" ipv4="$3" dir="$4" gen="$5" home="$6"
    local entry name conf value destination destinations
    local -a retire=()
    for entry in "$home"/*; do
        [[ -d "$entry" && ! -L "$entry" ]] || continue
        name="${entry##*/}"
        ip_ssl_ipv4 "${name%_ecc}" || continue
        conf="$entry/${name%_ecc}.conf"
        [[ -f "$conf" ]] || continue
        # Retire every legacy IP entry sharing this destination, including an older primary IP.
        destinations=$(sed -n "s/^Le_Real\(FullChain\|Cert\|Key\|CACert\)Path='\(.*\)'$/\2/p" "$conf") || return 1
        while IFS= read -r value; do
            case "${value##*/}" in fullchain.pem|privkey.pem) ;; *) continue ;; esac
            destination=$(cd -P -- "${value%/*}" 2>/dev/null && pwd -P) || continue
            if [[ "$destination" == "$dir" ]]; then
                retire+=("$name")
                break
            fi
        done <<< "$destinations"
    done
    # Retire unfinished orders for this IP. A completed cert without saved
    # destinations may be in use directly by another service.
    for name in "$ipv4" "${ipv4}_ecc"; do
        entry="$home/$name"
        conf="$entry/$ipv4.conf"
        [[ -d "$entry" && ! -L "$entry" ]] || continue
        [[ ! -s "$entry/fullchain.cer" && ! -s "$entry/$ipv4.cer" ]] || continue
        if [[ ! -f "$conf" ]] || ! grep -Eq "^Le_(Real(Cert|Key|CACert|FullChain)Path|(Pre|Post|Renew|Deploy)Hook|ReloadCmd)='[^']+" "$conf"; then
            retire+=("$name")
        fi
    done
    ((${#retire[@]})) || return 0
    # A scheduled runner must be able to restore retired entries after SIGKILL.
    ip_ssl_schedule "$state" "${acme%/*}" || return 1
    if ip_ssl_legacy_busy "$acme"; then
        printf 'Wait for the existing acme.sh command to finish, then retry IP certificate setup.\n' >&2
        return 1
    fi
    for name in "${retire[@]}"; do
        [[ -d "$home/$name" ]] || continue
        # Journal before the same-directory rename so a crash can restore it.
        printf '%s\n' "$name" >> "$state/pending/legacy" &&
            mv -T -- "$home/$name" "$home/.xui-retired-$gen-$name" || return 1
    done
    if ip_ssl_legacy_busy "$acme"; then
        printf 'An existing acme.sh command started during migration. Retry IP certificate setup after it exits.\n' >&2
        return 1
    fi
}

ip_ssl_recover() {
    local dir="$1" state="$1/.xui-ip-ssl" pending="$1/.xui-ip-ssl/pending"
    local gen home='' current='' entry held file name failed=0 previous=''
    # These directories are unpublished work or journals already detached from recovery.
    if ! rm -rf -- "$state/pending-init" "$state/pending-cleanup"; then
        printf 'Could not remove disposable IP certificate files at %s.\n' "$state" >&2
        return 1
    fi
    [[ -e "$pending" || -L "$pending" ]] || return 0
    if [[ ! -d "$pending" || -L "$pending" || ! -f "$pending/generation" ]] ||
        ! IFS= read -r gen < "$pending/generation" || [[ ! "$gen" =~ ^gen\.[a-zA-Z0-9]+$ ]]; then
        printf 'Invalid IP certificate generation journal. Keep recovery files at %s.\n' "$pending" >&2
        return 1
    fi
    current=$(readlink -- "$state/current") || current=''
    if [[ -f "$pending/home" ]] && ! IFS= read -r home < "$pending/home"; then
        printf 'Invalid ACME home in the IP certificate journal. Keep recovery files at %s.\n' "$pending" >&2
        return 1
    fi

    if [[ "$current" == "$gen" ]]; then
        # Commit is the pointer swap. Never roll back a committed generation.
        if [[ -f "$pending/legacy" ]]; then
            while IFS= read -r entry; do
                ip_ssl_ipv4 "${entry%_ecc}" && [[ -n "$home" ]] &&
                    rm -rf -- "$home/.xui-retired-$gen-$entry" || failed=1
            done < "$pending/legacy"
        fi
        if [[ -f "$state/$gen/previous" ]]; then IFS= read -r previous < "$state/$gen/previous" || failed=1; fi
        for entry in "$state"/gen.*; do
            name="${entry##*/}"
            [[ "$name" != "$gen" && "$name" != "$previous" ]] || continue
            rm -rf -- "$entry" || failed=1
        done
    else
        if [[ -f "$pending/live-changing" ]]; then
            for file in fullchain.pem privkey.pem; do
                if [[ -e "$pending/live/$file" || -L "$pending/live/$file" ]]; then
                    rm -f -- "$pending/restore" &&
                        cp -a -- "$pending/live/$file" "$pending/restore" &&
                        mv -Tf -- "$pending/restore" "$dir/$file" || failed=1
                else
                    rm -f -- "$dir/$file" || failed=1
                fi
            done
        fi
        # Keep stock cron away from the public paths until the original file
        # types are restored. A failed restore may still leave a live alias.
        if ((!failed)) && [[ -f "$pending/legacy" ]]; then
            while IFS= read -r entry; do
                if ! ip_ssl_ipv4 "${entry%_ecc}" || [[ -z "$home" ]]; then failed=1; continue; fi
                held="$home/.xui-retired-$gen-$entry"
                if [[ -e "$held" ]]; then
                    if [[ -e "$home/$entry" || -L "$home/$entry" ]] ||
                        ! mv -T -- "$held" "$home/$entry"; then
                        printf 'ACME recovery copy remains at %s\n' "$held" >&2
                        failed=1
                    fi
                elif [[ ! -d "$home/$entry" ]]; then
                    failed=1
                fi
            done < "$pending/legacy"
        fi
        if ((!failed)); then rm -rf -- "${state:?}/${gen:?}" || failed=1; fi
    fi
    if ((failed)); then
        printf 'IP certificate recovery could not complete. Keep recovery files at %s and retry after resolving the error.\n' "$pending" >&2
        return 1
    fi
    # Remove the journal from the recovery path before deleting any of its files.
    if ! rm -f -- "$state/pending-link" "$state/staging/fullchain.pem" "$state/staging/privkey.pem" ||
        ! mv -T -- "$pending" "$state/pending-cleanup"; then
        printf 'Could not detach the IP certificate journal at %s\n' "$pending" >&2
        return 1
    fi
    if ! rm -rf -- "$state/pending-cleanup"; then
        printf 'Could not remove the disposable IP certificate journal at %s\n' "$state/pending-cleanup" >&2
        return 1
    fi
}

ip_ssl_aliases() {
    local dir="$1" state="$1/.xui-ip-ssl" pending="$1/.xui-ip-ssl/pending"
    local file seed
    if [[ -f "$state/current/config" ]]; then
        for file in fullchain.pem privkey.pem; do
            [[ "$(readlink -- "$dir/$file")" == ".xui-ip-ssl/current/$file" ]] || return 1
        done
        return 0
    fi
    # The seed contains the original bytes, so converting either alias first
    # still exposes the same pair. The journal keeps the original file types.
    seed=$(mktemp -d "$state/gen.XXXXXX") || return 1
    for file in fullchain.pem privkey.pem; do
        if [[ -e "$pending/live/$file" || -L "$pending/live/$file" ]]; then
            # Follow the original live symlink relative to its own directory.
            cp -pL -- "$dir/$file" "$seed/$file" || return 1
        fi
    done
    ip_ssl_link "$state" "${seed##*/}" "$state/current" &&
        touch "$pending/live-changing" || return 1
    for file in fullchain.pem privkey.pem; do
        ip_ssl_link "$state" ".xui-ip-ssl/current/$file" "$dir/$file" || return 1
    done
}

ip_ssl_validate_pair() {
    local chain="$1" key="$2" ipv4="$3" ipv6="$4" cert_pub key_pub
    [[ -s "$chain" && -s "$key" ]] &&
        openssl crl2pkcs7 -nocrl -certfile "$chain" -out /dev/null &&
        openssl verify -purpose sslserver -untrusted "$chain" -verify_ip "$ipv4" "$chain" >/dev/null || return 1
    [[ -z "$ipv6" ]] || openssl verify -purpose sslserver -untrusted "$chain" -verify_ip "$ipv6" "$chain" >/dev/null || return 1
    cert_pub=$(openssl x509 -in "$chain" -pubkey -noout) &&
        key_pub=$(openssl pkey -in "$key" -passin pass: -pubout) &&
        [[ -n "$cert_pub" && "$cert_pub" == "$key_pub" ]]
}

ip_ssl_reload() {
    local gen="$1" reload="$2"
    if sh -c "$reload" 9>&-; then
        rm -f -- "$gen/reload-pending" ||
            printf 'Could not clear the IP certificate reload marker.\n' >&2
    else
        printf 'A valid certificate is installed. Panel reload failed and will be retried by the IP certificate job.\n' >&2
    fi
}

ip_ssl_schedule() (
    local state="$1" home="$2" command line existing
    [[ "$state" != *[$'\n\r%']* ]] || return 1
    # Different destinations share the user's crontab, but can order and stage in parallel.
    exec 8>>"$home/.xui-ip-crontab.lock" && flock -x 8 || return 1
    command=$(ip_ssl_shell_quote "$state/renew-v1")
    line="19 * * * * $command # x-ui managed IP certificate"
    if ! existing=$(LC_ALL=C crontab -l 2>&1); then
        case "$existing" in
            *"no crontab for "*|*"No such file or directory"*) existing='' ;;
            *) printf 'Could not read crontab: %s\n' "$existing" >&2; return 1 ;;
        esac
    fi
    if grep -Fxq -- "$line" <<< "$existing"; then return 0; fi
    { printf '%s\n' "$existing"; printf '%s\n' "$line"; } | crontab -
)

ip_ssl_account_config() (
    local home="$1" cert_home="$2" ACCOUNT_CONF_PATH=''
    # acme.sh sources account.conf after parsing --cert-home, so a saved
    # CERT_HOME overrides the command line. Keep this override private.
    if [[ -f "$home/account.conf" ]]; then
        # shellcheck disable=SC1091
        source "$home/account.conf" || return 1
    fi
    local original="${ACCOUNT_CONF_PATH:-$home/account.conf}"
    if [[ -f "$original" ]]; then cat -- "$original" || return 1; fi
    printf '\nCERT_HOME=%s\n' "$(ip_ssl_shell_quote "$cert_home")"
)

ip_ssl_legacy_home() (
    local home="$1" ACCOUNT_CONF_PATH='' CERT_HOME=''
    if [[ -f "$home/account.conf" ]]; then
        # shellcheck disable=SC1091
        source "$home/account.conf" || return 1
    fi
    if [[ -n "$ACCOUNT_CONF_PATH" && -f "$ACCOUNT_CONF_PATH" ]]; then
        # shellcheck disable=SC1090
        source "$ACCOUNT_CONF_PATH" || return 1
    fi
    printf '%s\n' "${CERT_HOME:-$home}"
)

ip_ssl_transaction() (
    local action="$1" acme="$2" ipv4="$3" ipv6="$4" port="$5" dir="$6" reload="$7"
    local state="$dir/.xui-ip-ssl" pending="$dir/.xui-ip-ssl/pending" home="${acme%/*}"
    local work gen file previous rc legacy_home stage="$state/staging" pending_init="$state/pending-init"
    local -a scope domains=(-d "$ipv4")
    mkdir -- "$pending_init" || return 1
    # Recovery runs under the caller's flock, including on normal exit.
    trap 'rc=$?; ip_ssl_recover "$dir" || rc=1; exit "$rc"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP

    # Publish only a journal with a complete generation record.
    work=$(mktemp -d "$pending_init/gen.XXXXXX") || return 1
    gen="${work##*/}"
    printf '%s\n' "$gen" > "$pending_init/generation" &&
        mkdir -- "$work/acme" "$pending_init/live" &&
        mv -T -- "$pending_init" "$pending" &&
        mv -T -- "$pending/$gen" "$state/$gen" || return 1
    work="$state/$gen"
    if [[ "$action" == issue ]]; then
        legacy_home=$(ip_ssl_legacy_home "$home") || return 1
        [[ "$legacy_home" == /* && "$legacy_home" != *[$'\n\r']* ]] || return 1
        printf '%s\n' "$legacy_home" > "$pending/home" &&
            ip_ssl_retire_legacy "$state" "$acme" "$ipv4" "$dir" "$gen" "$legacy_home" || return 1
    fi
    for file in fullchain.pem privkey.pem; do
        [[ ! -e "$dir/$file" && ! -L "$dir/$file" ]] ||
            cp -a -- "$dir/$file" "$pending/live/$file" || return 1
    done
    if [[ -f "$state/current/config" ]]; then
        previous=$(readlink -- "$state/current") &&
            printf '%s\n' "$previous" > "$work/previous" || return 1
    fi
    if [[ "$action" != issue ]]; then
        cp -a -- "$state/current/acme/." "$work/acme/" || return 1
    fi
    [[ ! -L "$stage" ]] && mkdir -p -- "$stage" && chmod 700 -- "$stage" &&
        rm -f -- "$stage/fullchain.pem" "$stage/privkey.pem" || return 1
    ip_ssl_account_config "$home" "$work/acme" > "$pending/account.conf" || return 1
    scope=(--home "$home" --cert-home "$work/acme" --accountconf "$pending/account.conf")
    # acme.sh saves destinations in single quotes. A fixed private working
    # directory makes relative install paths safe even with a quoted parent.
    cd -- "$state" || return 1
    if [[ "$action" == issue ]]; then
        [[ -z "$ipv6" ]] || domains+=(-d "$ipv6")
        if ! "$acme" --issue "${scope[@]}" "${domains[@]}" --keylength ec-256 --standalone "${IP_SSL_LISTEN_ARGS[@]}" \
            --server letsencrypt --certificate-profile shortlived --days 6 --httpport "$port" --force; then
            printf 'IP certificate issuance failed. Check external port 80 on each selected address.\n' >&2
            return 1
        fi
    else
        rc=0
        local -a force=()
        [[ "$action" != renew-force ]] || force=(--force)
        "$acme" --renew "${scope[@]}" -d "$ipv4" --ecc "${force[@]}" || rc=$?
        # acme.sh uses 2 when a certificate is not due for renewal.
        if ((rc == 2)); then return 0; fi
        ((rc == 0)) || return "$rc"
    fi
    # A renewal may already have copied to staging. Require both outputs from
    # this explicit install so an incomplete copy cannot reuse an older file.
    rm -f -- "$stage/fullchain.pem" "$stage/privkey.pem" || return 1
    if ! "$acme" --installcert "${scope[@]}" --ecc -d "$ipv4" --key-file staging/privkey.pem \
        --fullchain-file staging/fullchain.pem --reloadcmd ""; then
        printf 'Could not stage the IP certificate and key.\n' >&2
        return 1
    fi
    if ! ip_ssl_validate_pair "$stage/fullchain.pem" "$stage/privkey.pem" "$ipv4" "$ipv6"; then
        printf 'Staged IP certificate failed SAN, validity or private-key checks.\n' >&2
        return 1
    fi
    cp -- "$stage/privkey.pem" "$work/privkey.pem" &&
        cp -- "$stage/fullchain.pem" "$work/fullchain.pem" &&
        chmod 600 -- "$work/privkey.pem" && chmod 644 -- "$work/fullchain.pem" &&
        printf 'managed_acme=%q\nmanaged_ipv4=%q\nmanaged_ipv6=%q\nmanaged_reload=%q\n' "$acme" "$ipv4" "$ipv6" "$reload" > "$work/config" &&
        touch "$work/reload-pending" || return 1
    if [[ "$action" == issue ]]; then ip_ssl_schedule "$state" "$home" || return 1; fi
    ip_ssl_aliases "$dir" &&
        ip_ssl_link "$state" "$gen" "$state/current" || return 1
    ip_ssl_reload "$work" "$reload"
)

ip_ssl_scheduled() (
    local dir="$1" state="$1/.xui-ip-ssl" action="${2:-renew}"
    local managed_acme managed_ipv4 managed_ipv6 managed_reload
    ip_ssl_lock "$dir" && ip_ssl_recover "$dir" || return 1
    [[ -f "$state/current/config" ]] || return 0
    # This file is generated with Bash quoting under the private state directory.
    # shellcheck disable=SC1091
    source "$state/current/config" || return 1
    if [[ -f "$state/current/reload-pending" ]]; then ip_ssl_reload "$state/current" "$managed_reload"; fi
    ip_ssl_transaction "$action" "$managed_acme" "$managed_ipv4" "$managed_ipv6" '' "$dir" "$managed_reload"
)

ip_ssl_revoke_managed() (
    local dir="$1" state="$1/.xui-ip-ssl" managed_acme managed_ipv4 gen account
    ip_ssl_lock "$dir" && ip_ssl_recover "$dir" || return 1
    [[ -f "$state/current/config" ]] || return 1
    # shellcheck disable=SC1091
    source "$state/current/config" || return 1
    account=$(mktemp "$state/.account.XXXXXX") || return 1
    trap 'rm -f -- "$account"' EXIT
    ip_ssl_account_config "${managed_acme%/*}" "$state/current/acme" > "$account" || return 1
    "$managed_acme" --revoke --home "${managed_acme%/*}" --cert-home "$state/current/acme" --accountconf "$account" -d "$managed_ipv4" --ecc ||
        printf 'CA revocation failed. Removing local renewal state and files.\n' >&2
    # Keep the lock inode and inert scheduled runner for later issuance.
    rm -f -- "$state/current" "$dir/fullchain.pem" "$dir/privkey.pem" || return 1
    for gen in "$state"/gen.*; do rm -rf -- "$gen" || return 1; done
)

ip_ssl_write_runner() {
    local state="$1" temp
    temp=$(mktemp "$state/.runner.XXXXXX") || return 1
    if {
        printf '#!/bin/bash\n# x-ui managed IP certificate deployment v1\n'
        # The OpenRC service commands live in /sbin on Alpine.
        # shellcheck disable=SC2016
        printf 'export PATH="${PATH:+$PATH:}/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"\n'
        declare -f ip_ssl_ipv4 ip_ssl_shell_quote ip_ssl_link ip_ssl_lock ip_ssl_legacy_busy \
            ip_ssl_retire_legacy ip_ssl_recover ip_ssl_aliases ip_ssl_validate_pair ip_ssl_reload \
            ip_ssl_schedule ip_ssl_account_config ip_ssl_legacy_home ip_ssl_transaction ip_ssl_scheduled
        # shellcheck disable=SC2016
        printf '\nip_ssl_scheduled "$(cd -- "$(dirname -- "$0")/.." && pwd -P)"\n'
    } > "$temp" && chmod 700 -- "$temp" && mv -Tf -- "$temp" "$state/renew-v1"; then
        return 0
    fi
    rm -f -- "$temp" || printf 'Could not remove incomplete renewal helper %s\n' "$temp" >&2
    return 1
}

# The renewal job runs the helpers it was written with, so an update has to rewrite it.
ip_ssl_refresh_runner() {
    local state="$1/.xui-ip-ssl"
    [[ ! -f "$state/renew-v1" ]] || ip_ssl_write_runner "$state"
}

ip_ssl_issue_and_install() (
    local acme="$1" ipv4="$2" ipv6="$3" port="$4" dir="$5" reload="$6"
    if ! ip_ssl_ipv4 "$ipv4" || { [[ -n "$ipv6" ]] && ! ip_ssl_public_ipv6 "$ipv6"; }; then
        printf 'Invalid IP certificate identifier; no ACME request was sent.\n' >&2
        return 1
    fi
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || return 1
    [[ "$acme" == /* && "$acme" != *[$'\n\r']* && "$dir" == /* && "$dir" != *[$'\n\r%']* ]] || return 1
    command -v crontab >/dev/null || { printf 'IP certificate renewal requires crontab.\n' >&2; return 1; }
    ip_ssl_lock "$dir" && dir=$(cd -- "$dir" && pwd -P) && acme=$(readlink -f -- "$acme") &&
        ip_ssl_recover "$dir" || return 1
    ip_ssl_prepare_listener "$acme" "$port" "$ipv6" &&
        ip_ssl_write_runner "$dir/.xui-ip-ssl" &&
        ip_ssl_transaction issue "$acme" "$ipv4" "$ipv6" "$port" "$dir" "$reload"
)
# END GENERATED IP SSL HELPERS
is_ip() {
    is_ipv4 "$1" || is_ipv6 "$1"
}
is_domain() {
    [[ "$1" =~ ^([A-Za-z0-9](-*[A-Za-z0-9])*\.)+(xn--[a-z0-9]{2,}|[A-Za-z]{2,})$ ]] && return 0 || return 1
}

# acme.sh's standalone server binds IPv4 by default; --listen-v6 makes it
# v6-only, which breaks HTTP-01 validation when the domain's A record points
# at this host's IPv4 (#4994). Only force IPv6 when the host has no global
# IPv4 address at all.
acme_listen_flag() {
    if ip -4 addr show scope global 2> /dev/null | grep -q "inet "; then
        echo ""
    else
        echo "--listen-v6"
    fi
}

# Port helpers
is_port_in_use() {
    local port="$1"
    if command -v ss > /dev/null 2>&1; then
        ss -ltn 2> /dev/null | awk -v p=":${port}$" '$4 ~ p {found = 1} END {exit !found}'
        return
    fi
    if command -v netstat > /dev/null 2>&1; then
        netstat -lnt 2> /dev/null | awk -v p=":${port}$" '$4 ~ p {found = 1} END {exit !found}'
        return
    fi
    if command -v lsof > /dev/null 2>&1; then
        lsof -nP -iTCP:${port} -sTCP:LISTEN > /dev/null 2>&1 && return 0
    fi
    return 1
}

normalize_panel_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] || return 1
    # Strip leading zeros before bounding the length and doing arithmetic:
    # Bash and the Go flag parser otherwise interpret leading zeros as octal.
    port="${port#"${port%%[!0]*}"}"
    [[ -n "$port" && ${#port} -le 5 ]] || return 1
    ((10#$port <= 65535)) || return 1
    printf '%s\n' "$port"
}

# Print only the selected decimal port to stdout; prompts/notices use stderr.
select_panel_port() {
    local confirm=n port attempt
    if [[ "$NONINTERACTIVE" == 1 ]]; then
        [[ -z "${XUI_PANEL_PORT+x}" ]] || confirm=y
    else
        while true; do
            if ! IFS= read -rp "Would you like to customize the Panel Port settings? (If not, a random port will be applied) [y/N]: " confirm; then
                echo 'Cannot read the panel port confirmation; aborting.' >&2
                return 1
            fi
            confirm="${confirm#"${confirm%%[![:space:]]*}"}"
            confirm="${confirm%"${confirm##*[![:space:]]}"}"
            case "${confirm,,}" in
                y | yes) break ;;
                n | no | '') confirm=n; break ;;
                *) echo 'Please answer yes or no (Enter defaults to No).' >&2 ;;
            esac
        done
    fi

    if [[ "$confirm" == n ]]; then
        for ((attempt = 0; attempt < 100; attempt++)); do
            if ! port=$(shuf -i 1024-62000 -n 1); then
                echo 'Failed to generate a random panel port.' >&2
                return 1
            fi
            if port=$(normalize_panel_port "$port") && ! is_port_in_use "$port"; then
                echo "Generated random port: $port" >&2
                printf '%s\n' "$port"
                return 0
            fi
        done
        echo 'Could not find an available random panel port; aborting.' >&2
        return 1
    fi

    while true; do
        if [[ "$NONINTERACTIVE" == 1 ]]; then
            port="$XUI_PANEL_PORT"
        elif ! read -rp 'Please set up the panel port: ' port; then
            echo 'Cannot read the custom panel port; aborting.' >&2
            return 1
        fi
        if ! port=$(normalize_panel_port "$port"); then
            echo 'Invalid port. Enter a number between 1 and 65535.' >&2
        elif is_port_in_use "$port"; then
            echo "Port $port is already in use. Choose another panel port." >&2
        else
            echo "Your Panel Port is: $port" >&2
            printf '%s\n' "$port"
            return 0
        fi
        [[ "$NONINTERACTIVE" != 1 ]] || return 1
    done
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

install_base() {
    case "${release}" in
        ubuntu | debian | armbian)
            apt_retry update && apt_retry install -y -q curl tar tzdata socat ca-certificates openssl &&
                apt_retry install -y -q --no-install-recommends cron
            ;;
        fedora | amzn | virtuozzo | rhel | almalinux | rocky | ol)
            dnf makecache -y && dnf install -y -q cronie curl tar tzdata socat ca-certificates openssl
            ;;
        centos)
            if [[ "${VERSION_ID}" =~ ^7 ]]; then
                yum makecache -y && yum install -y cronie curl tar tzdata socat ca-certificates openssl
            else
                dnf makecache -y && dnf install -y -q cronie curl tar tzdata socat ca-certificates openssl
            fi
            ;;
        arch | manjaro | parch)
            pacman -Sy --noconfirm cronie curl tar tzdata socat ca-certificates openssl
            ;;
        opensuse-tumbleweed | opensuse-leap)
            zypper refresh && zypper -q install -y cron curl tar timezone socat ca-certificates openssl
            ;;
        alpine)
            apk update && apk add dcron curl tar tzdata socat ca-certificates openssl flock
            ;;
        *)
            apt_retry update && apt_retry install -y -q cron curl tar tzdata socat ca-certificates openssl
            ;;
    esac
}

gen_random_string() {
    local length="$1"
    openssl rand -base64 $((length * 2)) \
        | tr -dc 'a-zA-Z0-9' \
        | head -c "$length"
}

# prompt_or_default VARNAME "prompt text" "default" [ENV_NAME]
# Interactive: read into VARNAME. Non-interactive: VARNAME = ${ENV_NAME:-default}.
# ENV_NAME defaults to VARNAME when omitted. Keeps every interactive prompt
# string byte-for-byte identical to the original `read -rp`.
prompt_or_default() {
    local __var="$1" __prompt="$2" __default="$3" __env="${4:-$1}"
    if [[ "$NONINTERACTIVE" == "1" ]]; then
        printf -v "$__var" '%s' "${!__env:-$__default}"
    else
        # shellcheck disable=SC2229
        read -rp "$__prompt" "$__var"
    fi
}

# write_install_result <user> <pass> <port> <webpath> <scheme> <host> <token> <dbtype>
# Persists a parseable, root-only credentials file consumed by cloud-init/MOTD.
# Values are written with printf '%q' so a pinned password/username containing
# spaces, quotes, $(...) or backticks is shell-escaped and the file stays safely
# source-able (consumers do '. install-result.env'). For the alphanumeric random
# values gen_random_string emits, %q is a no-op. This is a DIFFERENT file from the
# Postgres env file (/etc/default/x-ui).
write_install_result() {
    local u="$1" p="$2" port="$3" wbp="$4" scheme="$5" host="$6" token="$7" dbtype="$8"
    local result_file="/etc/x-ui/install-result.env"
    local url_host="${host:-SERVER_IP_UNKNOWN}"
    install -d -m 700 /etc/x-ui 2> /dev/null
    local prev_umask
    prev_umask=$(umask)
    umask 077
    if ! {
        printf 'XUI_USERNAME=%q\n' "$u"
        printf 'XUI_PASSWORD=%q\n' "$p"
        printf 'XUI_PANEL_PORT=%q\n' "$port"
        printf 'XUI_WEB_BASE_PATH=%q\n' "$wbp"
        printf 'XUI_ACCESS_URL=%q\n' "${scheme}://${url_host}:${port}/${wbp}"
        printf 'XUI_API_TOKEN=%q\n' "$token"
        printf 'XUI_DB_TYPE=%q\n' "$dbtype"
    } > "$result_file"; then
        umask "$prev_umask"
        echo -e "${yellow}Warning: failed to write ${result_file}.${plain}" >&2
        return 1
    fi
    umask "$prev_umask"
    chmod 600 "$result_file" 2> /dev/null
    chown root:root "$result_file" 2> /dev/null || true
    echo -e "${green}Install result written to ${result_file} (mode 600).${plain}"
}

# RHEL-family initdb writes pg_hba.conf host rules with ident auth, which
# compares the OS username against the Postgres role and always rejects the
# randomly generated panel role over TCP (#5806). Prepend password-auth rules
# scoped to the panel database; first match wins, and md5 also accepts
# scram-sha-256-stored verifiers, so this works on every supported distro.
pg_ensure_hba_password_auth() {
    local pg_db="$1"
    local hba_file
    hba_file=$(sudo -u postgres psql -tAc 'SHOW hba_file' 2> /dev/null | tr -d '[:space:]')
    [[ -n "${hba_file}" && -f "${hba_file}" ]] || return 0
    grep -Eq "^host[[:space:]]+${pg_db}[[:space:]]" "${hba_file}" && return 0
    local tmp
    tmp=$(mktemp) || return 1
    {
        echo "# Added by 3x-ui: allow password logins for the panel database."
        echo "host    ${pg_db}    all    127.0.0.1/32    md5"
        echo "host    ${pg_db}    all    ::1/128         md5"
        cat "${hba_file}"
    } > "${tmp}" || {
        rm -f "${tmp}"
        return 1
    }
    cat "${tmp}" > "${hba_file}" || {
        rm -f "${tmp}"
        return 1
    }
    rm -f "${tmp}"
    sudo -u postgres psql -tAc 'SELECT pg_reload_conf()' > /dev/null 2>&1 || true
}

# New installs get this PostgreSQL major from the official PGDG repository; distros or
# CPU architectures PGDG does not build for fall back to the distribution's own package.
PG_TARGET_MAJOR=18

pg_has_debian_cluster() {
    command -v pg_lsclusters > /dev/null 2>&1 && [[ -n "$(pg_lsclusters -h 2> /dev/null)" ]]
}

# Installs postgresql-${PG_TARGET_MAJOR} from apt.postgresql.org. On failure it removes the
# repository it added, so an unsupported release cannot break later `apt-get update` runs.
pg_apt_install_pgdg_server() {
    local list added_lists=()
    for list in /etc/apt/sources.list.d/pgdg.list /etc/apt/sources.list.d/pgdg.sources; do
        [[ -e "${list}" ]] || added_lists+=("${list}")
    done
    if apt_retry install -y -q postgresql-common ca-certificates gnupg \
        && wait_apt_locks \
        && DEBIAN_FRONTEND=noninteractive /usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y >&2 \
        && apt_retry install -y -q "postgresql-${PG_TARGET_MAJOR}"; then
        return 0
    fi
    for list in "${added_lists[@]}"; do
        rm -f "${list}"
    done
    apt_retry update || true
    echo -e "${yellow}PostgreSQL ${PG_TARGET_MAJOR} is not available for this system; installing the distribution's PostgreSQL instead.${plain}" >&2
    return 1
}

# Installs postgresql${PG_TARGET_MAJOR}-server from the PGDG yum repository (EL 8+ only); on
# failure it undoes the repository and module changes it made. The caller runs initdb.
pg_el_install_pgdg_server() {
    local elver
    elver=$(rpm -E %rhel 2> /dev/null)
    [[ "${elver}" =~ ^[0-9]+$ && "${elver}" -ge 8 ]] && command -v dnf > /dev/null 2>&1 || return 1
    [[ -f /var/lib/pgsql/data/PG_VERSION ]] && return 1
    local added_repo=false
    if ! rpm -q pgdg-redhat-repo > /dev/null 2>&1; then
        if dnf install -y -q "https://download.postgresql.org/pub/repos/yum/reporpms/EL-${elver}-$(uname -m)/pgdg-redhat-repo-latest.noarch.rpm" >&2; then
            added_repo=true
            dnf -qy module disable postgresql > /dev/null 2>&1 || true
        fi
    fi
    if rpm -q pgdg-redhat-repo > /dev/null 2>&1 \
        && dnf install -y -q "postgresql${PG_TARGET_MAJOR}-server" "postgresql${PG_TARGET_MAJOR}-contrib" >&2; then
        return 0
    fi
    if [[ "${added_repo}" == "true" ]]; then
        dnf -qy module reset postgresql > /dev/null 2>&1 || true
        dnf remove -y -q pgdg-redhat-repo >&2 || true
    fi
    echo -e "${yellow}PostgreSQL ${PG_TARGET_MAJOR} is not available for this system; installing the distribution's PostgreSQL instead.${plain}" >&2
    return 1
}

install_postgres_local() {
    local pg_user pg_pass
    pg_pass=$(gen_random_string 24)
    local pg_db="xui"
    local pg_host="127.0.0.1"
    local pg_port="5432"

    local pg_service="postgresql"
    case "${release}" in
        ubuntu | debian | armbian)
            if ! (command -v psql > /dev/null 2>&1 && id -u postgres > /dev/null 2>&1 && pg_has_debian_cluster); then
                apt_retry update || return 1
                if pg_has_debian_cluster || ! pg_apt_install_pgdg_server; then
                    apt_retry install -y -q postgresql || return 1
                fi
            fi
            ;;
        fedora | amzn | virtuozzo | rhel | almalinux | rocky | ol | centos)
            if [[ "${release}" != "fedora" && "${release}" != "amzn" ]] && pg_el_install_pgdg_server; then
                pg_service="postgresql-${PG_TARGET_MAJOR}"
                [[ -f "/var/lib/pgsql/${PG_TARGET_MAJOR}/data/PG_VERSION" ]] \
                    || "/usr/pgsql-${PG_TARGET_MAJOR}/bin/postgresql-${PG_TARGET_MAJOR}-setup" initdb >&2 || return 1
            else
                if [[ "${release}" == "centos" && "${VERSION_ID}" =~ ^7 ]]; then
                    yum install -y postgresql-server postgresql-contrib >&2 || return 1
                else
                    dnf install -y -q postgresql-server postgresql-contrib >&2 || return 1
                fi
                [[ -d /var/lib/pgsql/data && -f /var/lib/pgsql/data/PG_VERSION ]] || postgresql-setup --initdb >&2 || return 1
            fi
            ;;
        arch | manjaro | parch)
            pacman -Sy --noconfirm postgresql >&2 || return 1
            if [[ ! -f /var/lib/postgres/data/PG_VERSION ]]; then
                sudo -u postgres initdb -D /var/lib/postgres/data >&2 || return 1
            fi
            ;;
        opensuse-tumbleweed | opensuse-leap)
            zypper -q install -y postgresql-server postgresql-contrib >&2 || return 1
            if [[ ! -f /var/lib/pgsql/data/PG_VERSION ]]; then
                install -d -o postgres -g postgres -m 700 /var/lib/pgsql/data >&2 || return 1
                su - postgres -c "initdb -D /var/lib/pgsql/data" >&2 || return 1
            fi
            ;;
        alpine)
            apk add --no-cache postgresql postgresql-contrib >&2 || return 1
            if [[ ! -f /var/lib/postgresql/data/PG_VERSION ]]; then
                /etc/init.d/postgresql setup >&2 || return 1
            fi
            rc-update add postgresql default >&2 2> /dev/null || true
            rc-service postgresql start >&2 || return 1
            ;;
        *)
            echo -e "${red}Unsupported distro for automatic PostgreSQL install: ${release}${plain}" >&2
            return 1
            ;;
    esac

    if [[ "${release}" != "alpine" ]]; then
        systemctl enable --now "${pg_service}" >&2 || return 1
    fi

    # On Debian/Ubuntu postgresql.service is a Type=oneshot wrapper; ensure any
    # installed cluster is actually started if it remained down.
    if command -v pg_lsclusters > /dev/null 2>&1 && command -v pg_ctlcluster > /dev/null 2>&1; then
        local c_ver c_name c_port c_status
        while read -r c_ver c_name c_port c_status _; do
            if [[ -n "$c_ver" && -n "$c_name" && "$c_status" == "down" ]]; then
                pg_ctlcluster "$c_ver" "$c_name" start >&2 || true
            fi
        done < <(pg_lsclusters -h 2> /dev/null)
    fi

    # Wait for the server to accept local SQL connections before querying port/roles.
    local i
    for ((i = 0; i < 30; i++)); do
        sudo -u postgres psql -tAc 'SELECT 1' > /dev/null 2>&1 && break
        sleep 1
    done
    if ! sudo -u postgres psql -tAc 'SELECT 1' > /dev/null 2>&1; then
        echo -e "${red}PostgreSQL did not become ready after startup.${plain}" >&2
        return 1
    fi

    pg_port=$(pg_detect_port)

    local existing_owner=""
    existing_owner=$(sudo -u postgres psql -p "${pg_port}" -tAc \
        "SELECT pg_catalog.pg_get_userbyid(datdba) FROM pg_database WHERE datname='${pg_db}'" 2> /dev/null \
        | tr -d '[:space:]')
    if [[ -n "${existing_owner}" && "${existing_owner}" != "postgres" ]]; then
        pg_user="${existing_owner}"
    else
        pg_user=$(gen_random_string 8)
    fi

    # Idempotent role/db creation. Identifiers are double-quoted because a
    # random username may start with a digit, which Postgres rejects unquoted.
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

    pg_ensure_hba_password_auth "${pg_db}" \
        || echo -e "${yellow}Warning: could not update pg_hba.conf; PostgreSQL may reject the panel's TCP login (ident auth).${plain}" >&2

    tune_postgres_local || true

    if ! pg_wait_ready "${pg_port}" 30 ""; then
        echo -e "${red}PostgreSQL is not accepting TCP connections on ${pg_host}:${pg_port}.${plain}" >&2
        command -v pg_lsclusters > /dev/null 2>&1 && pg_lsclusters >&2 || true
        return 1
    fi

    local pg_pass_enc
    pg_pass_enc=$(printf '%s' "${pg_pass}" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's/@/%40/g' -e 's|/|%2F|g' -e 's/?/%3F/g' -e 's/#/%23/g')

    if [[ -n "${PG_CRED_FILE:-}" ]]; then
        local prev_umask
        prev_umask=$(umask)
        umask 077
        if ! cat > "${PG_CRED_FILE}" << EOF; then
PG_USER=${pg_user}
PG_PASS=${pg_pass}
PG_HOST=${pg_host}
PG_PORT=${pg_port}
PG_DB=${pg_db}
EOF
            umask "${prev_umask}"
            echo -e "${red}Failed to write PostgreSQL credentials to ${PG_CRED_FILE}${plain}" >&2
            return 1
        fi
        umask "${prev_umask}"
    fi

    echo "postgres://${pg_user}:${pg_pass_enc}@${pg_host}:${pg_port}/${pg_db}?sslmode=disable"
    return 0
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
    # On Debian/Ubuntu, postgresql.service is a Type=oneshot umbrella unit that
    # restarts postgresql@<ver>-<cluster>.service asynchronously; restarting the
    # real cluster unit (or pg_ctlcluster) blocks until the new postmaster is up.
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
    # Never request more shared_buffers than half of currently available RAM
    # (e.g. when tuning runs while Xray is still active on a busy VPS).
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

    # Skip restarting PostgreSQL if the tuning file is unchanged, already loaded,
    # and TCP 127.0.0.1 is already accepting connections.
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

    # Roll back tuning drop-in if PostgreSQL failed to start cleanly (e.g. tight container RAM/shm).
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

ensure_pg_client() {
    if command -v pg_dump > /dev/null 2>&1 && command -v pg_restore > /dev/null 2>&1; then
        return 0
    fi
    echo -e "${yellow}Installing PostgreSQL client tools (pg_dump/pg_restore) for in-panel backup...${plain}" >&2
    case "${release}" in
        ubuntu | debian | armbian)
            apt_retry update && apt_retry install -y -q postgresql-client || return 1
            ;;
        fedora | amzn | virtuozzo | rhel | almalinux | rocky | ol)
            dnf install -y -q postgresql >&2 || return 1
            ;;
        centos)
            if [[ "${VERSION_ID}" =~ ^7 ]]; then
                yum install -y postgresql >&2 || return 1
            else
                dnf install -y -q postgresql >&2 || return 1
            fi
            ;;
        arch | manjaro | parch)
            pacman -Sy --noconfirm postgresql >&2 || return 1
            ;;
        opensuse-tumbleweed | opensuse-leap)
            zypper -q install -y postgresql >&2 || return 1
            ;;
        alpine)
            apk add --no-cache postgresql-client >&2 || return 1
            ;;
        *)
            return 1
            ;;
    esac
    command -v pg_dump > /dev/null 2>&1 && command -v pg_restore > /dev/null 2>&1
}

install_acme() {
    echo -e "${green}Installing acme.sh for SSL certificate management...${plain}"
    cd ~ || return 1
    curl -s https://get.acme.sh | sh > /dev/null 2>&1
    if [ $? -ne 0 ]; then
        echo -e "${red}Failed to install acme.sh${plain}"
        return 1
    else
        echo -e "${green}acme.sh installed successfully${plain}"
    fi
    return 0
}

setup_ssl_certificate() {
    local domain="$1"
    local server_ip="$2"
    local existing_port="$3"
    local existing_webBasePath="$4"

    echo -e "${green}Setting up SSL certificate...${plain}"

    # Check if acme.sh is installed
    if ! command -v ~/.acme.sh/acme.sh &> /dev/null; then
        install_acme
        if [ $? -ne 0 ]; then
            echo -e "${yellow}Failed to install acme.sh, skipping SSL setup${plain}"
            return 1
        fi
    fi

    # Create certificate directory
    local certPath="/root/cert/${domain}"
    mkdir -p "$certPath"

    # Issue certificate
    echo -e "${green}Issuing SSL certificate for ${domain}...${plain}"
    echo -e "${yellow}Note: Port 80 must be open and accessible from the internet${plain}"

    ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt --force > /dev/null 2>&1
    ~/.acme.sh/acme.sh --issue -d ${domain} $(acme_listen_flag) --standalone --httpport 80 --force

    if [ $? -ne 0 ]; then
        echo -e "${yellow}Failed to issue certificate for ${domain}${plain}"
        echo -e "${yellow}Please ensure port 80 is open and try again later with: x-ui${plain}"
        rm -rf ~/.acme.sh/${domain} ~/.acme.sh/${domain}_ecc 2> /dev/null
        rm -rf "$certPath" 2> /dev/null
        return 1
    fi

    # Install certificate
    ~/.acme.sh/acme.sh --installcert --force -d ${domain} \
        --key-file /root/cert/${domain}/privkey.pem \
        --fullchain-file /root/cert/${domain}/fullchain.pem \
        --reloadcmd "systemctl restart x-ui" > /dev/null 2>&1

    if [ $? -ne 0 ]; then
        echo -e "${yellow}Failed to install certificate${plain}"
        return 1
    fi

    # Enable auto-renew
    ~/.acme.sh/acme.sh --upgrade --auto-upgrade > /dev/null 2>&1
    # Secure permissions: private key readable only by owner
    chmod 600 $certPath/privkey.pem 2> /dev/null
    chmod 644 $certPath/fullchain.pem 2> /dev/null

    # Set certificate for panel
    local webCertFile="/root/cert/${domain}/fullchain.pem"
    local webKeyFile="/root/cert/${domain}/privkey.pem"

    if [[ -f "$webCertFile" && -f "$webKeyFile" ]]; then
        ${xui_folder}/x-ui cert -webCert "$webCertFile" -webCertKey "$webKeyFile" > /dev/null 2>&1
        echo -e "${green}SSL certificate installed and configured successfully!${plain}"
        return 0
    else
        echo -e "${yellow}Certificate files not found${plain}"
        return 1
    fi
}

# Issue Let's Encrypt IP certificate with shortlived profile (~6 days validity)
# Requires acme.sh and port 80 open for HTTP-01 challenge
setup_ip_certificate() {
    local ipv4="$1"
    local ipv6="${2:-}"
    local certDir="${3:-/root/cert/ip}"
    if ! ip_ssl_ipv4 "$ipv4" || { [[ -n "$ipv6" ]] && ! ip_ssl_public_ipv6 "$ipv6"; }; then
        printf 'Invalid IP certificate identifier.\n' >&2
        return 1
    fi

    echo -e "${green}Setting up Let's Encrypt IP certificate (shortlived profile)...${plain}"
    echo -e "${yellow}Note: IP certificates are valid for ~6 days and will auto-renew.${plain}"
    echo -e "${yellow}Default listener is port 80. If you choose another port, ensure external port 80 forwards to it.${plain}"

    # Check for acme.sh
    if ! command -v ~/.acme.sh/acme.sh &> /dev/null; then
        install_acme
        if [ $? -ne 0 ]; then
            echo -e "${red}Failed to install acme.sh${plain}"
            return 1
        fi
    fi

    local reloadCmd="systemctl restart x-ui 2>/dev/null || rc-service x-ui restart 2>/dev/null"

    # Choose port for HTTP-01 listener (default 80, prompt override)
    local WebPort=""
    prompt_or_default WebPort "Port to use for ACME HTTP-01 listener (default 80): " "80" XUI_ACME_HTTP_PORT
    WebPort="${WebPort:-80}"
    if ! [[ "${WebPort}" =~ ^[0-9]+$ ]] || ((WebPort < 1 || WebPort > 65535)); then
        echo -e "${red}Invalid port provided. Falling back to 80.${plain}"
        WebPort=80
    fi
    echo -e "${green}Using port ${WebPort} for standalone validation.${plain}"
    if [[ "${WebPort}" -ne 80 ]]; then
        echo -e "${yellow}Reminder: Let's Encrypt still connects on port 80; forward external port 80 to ${WebPort}.${plain}"
    fi

    # Ensure chosen port is available
    while true; do
        if is_port_in_use "${WebPort}"; then
            echo -e "${yellow}Port ${WebPort} is in use.${plain}"

            local alt_port=""
            if [[ "$NONINTERACTIVE" == "1" ]]; then
                echo -e "${red}Port ${WebPort} is busy; cannot proceed in non-interactive mode.${plain}"
                return 1
            fi
            read -rp "Enter another port for acme.sh standalone listener (leave empty to abort): " alt_port
            alt_port="${alt_port// /}"
            if [[ -z "${alt_port}" ]]; then
                echo -e "${red}Port ${WebPort} is busy; cannot proceed.${plain}"
                return 1
            fi
            if ! [[ "${alt_port}" =~ ^[0-9]+$ ]] || ((alt_port < 1 || alt_port > 65535)); then
                echo -e "${red}Invalid port provided.${plain}"
                return 1
            fi
            WebPort="${alt_port}"
            continue
        else
            echo -e "${green}Port ${WebPort} is free and ready for standalone validation.${plain}"
            break
        fi
    done

    ip_ssl_enable_openrc_cron "$release" || return 1
    if [[ -n "${XUI_ACME_EMAIL:-}" ]]; then
        ~/.acme.sh/acme.sh --register-account --server letsencrypt -m "${XUI_ACME_EMAIL}" \
            || echo -e "${yellow}Could not register ${XUI_ACME_EMAIL} with Let's Encrypt; continuing without it.${plain}"
    fi
    if ! ip_ssl_issue_and_install "$HOME/.acme.sh/acme.sh" "$ipv4" "$ipv6" "$WebPort" "$certDir" "$reloadCmd"; then
        return 1
    fi
    echo -e "${green}Certificate files installed and verified successfully${plain}"
    ~/.acme.sh/acme.sh --upgrade --auto-upgrade > /dev/null 2>&1

    # Configure panel to use the certificate
    echo -e "${green}Setting certificate paths for the panel...${plain}"
    ${xui_folder}/x-ui cert -webCert "${certDir}/fullchain.pem" -webCertKey "${certDir}/privkey.pem"

    if [ $? -ne 0 ]; then
        echo -e "${yellow}Warning: Could not set certificate paths automatically${plain}"
        echo -e "${yellow}Certificate files are at:${plain}"
        echo -e "  Cert: ${certDir}/fullchain.pem"
        echo -e "  Key:  ${certDir}/privkey.pem"
    else
        echo -e "${green}Certificate paths configured successfully${plain}"
    fi

    echo -e "${green}IP certificate installed and configured successfully!${plain}"
    echo -e "${green}Certificate valid for ~6 days, auto-renews via the x-ui IP certificate job.${plain}"
    return 0
}

# Comprehensive manual SSL certificate issuance via acme.sh
ssl_cert_issue() {
    local existing_webBasePath=$(${xui_folder}/x-ui setting -show | grep 'webBasePath:' | awk -F': ' '{print $2}' | tr -d '[:space:]' | sed 's#^/##')
    local existing_port=$(${xui_folder}/x-ui setting -show | grep 'port:' | awk -F': ' '{print $2}' | tr -d '[:space:]')

    # check for acme.sh first
    if ! command -v ~/.acme.sh/acme.sh &> /dev/null; then
        echo "acme.sh could not be found. Installing now..."
        cd ~ || return 1
        curl -s https://get.acme.sh | sh
        if [ $? -ne 0 ]; then
            echo -e "${red}Failed to install acme.sh${plain}"
            return 1
        else
            echo -e "${green}acme.sh installed successfully${plain}"
        fi
    fi

    # get the domain here, and we need to verify it
    local domain=""
    if [[ "$NONINTERACTIVE" == "1" ]]; then
        domain="${XUI_DOMAIN// /}"
        if [[ -z "$domain" ]] || ! is_domain "$domain"; then
            echo -e "${red}XUI_SSL_MODE=domain requires a valid XUI_DOMAIN (got: '${XUI_DOMAIN:-}').${plain}"
            return 1
        fi
    else
        while true; do
            read -rp "Please enter your domain name: " domain
            domain="${domain// /}" # Trim whitespace

            if [[ -z "$domain" ]]; then
                echo -e "${red}Domain name cannot be empty. Please try again.${plain}"
                continue
            fi

            if ! is_domain "$domain"; then
                echo -e "${red}Invalid domain format: ${domain}. Please enter a valid domain name.${plain}"
                continue
            fi

            break
        done
    fi
    echo -e "${green}Your domain is: ${domain}, checking it...${plain}"
    SSL_ISSUED_DOMAIN="${domain}"

    # detect existing certificate and reuse it only if its files are actually
    # present and non-empty. acme.sh stores ECC certs under ${domain}_ecc and RSA
    # certs under ${domain}; a failed issuance can leave a domain entry in --list
    # with no usable cert files, which must not be reused (it produces a 0-byte
    # fullchain.pem). Broken partial state is cleaned up so issuance can proceed.
    local cert_exists=0
    if ~/.acme.sh/acme.sh --list 2> /dev/null | awk '{print $1}' | grep -Fxq "${domain}"; then
        local acmeCertDir=""
        if [[ -s ~/.acme.sh/${domain}_ecc/fullchain.cer && -s ~/.acme.sh/${domain}_ecc/${domain}.key ]]; then
            acmeCertDir=~/.acme.sh/${domain}_ecc
        elif [[ -s ~/.acme.sh/${domain}/fullchain.cer && -s ~/.acme.sh/${domain}/${domain}.key ]]; then
            acmeCertDir=~/.acme.sh/${domain}
        fi
        if [[ -n "${acmeCertDir}" ]]; then
            cert_exists=1
            local certInfo=$(~/.acme.sh/acme.sh --list 2> /dev/null | grep -F "${domain}")
            echo -e "${yellow}Existing certificate found for ${domain}, will reuse it.${plain}"
            [[ -n "${certInfo}" ]] && echo "$certInfo"
        else
            echo -e "${yellow}Found incomplete acme.sh state for ${domain} (no valid certificate files); cleaning it up and re-issuing.${plain}"
            rm -rf ~/.acme.sh/${domain} ~/.acme.sh/${domain}_ecc
        fi
    fi
    if [[ ${cert_exists} -eq 0 ]]; then
        echo -e "${green}Your domain is ready for issuing certificates now...${plain}"
    fi

    # create a directory for the certificate
    certPath="/root/cert/${domain}"
    if [ ! -d "$certPath" ]; then
        mkdir -p "$certPath"
    else
        rm -rf "$certPath"
        mkdir -p "$certPath"
    fi

    # get the port number for the standalone server
    local WebPort=80
    prompt_or_default WebPort "Please choose which port to use (default is 80): " "80" XUI_ACME_HTTP_PORT
    if [[ -z ${WebPort} ]]; then
        WebPort=80
    elif [[ ! ${WebPort} =~ ^[1-9][0-9]*$ || ${WebPort} -gt 65535 ]]; then
        echo -e "${yellow}Your input ${WebPort} is invalid, will use default port 80.${plain}"
        WebPort=80
    fi
    echo -e "${green}Will use port: ${WebPort} to issue certificates. Please make sure this port is open.${plain}"

    # Stop panel temporarily
    echo -e "${yellow}Stopping panel temporarily...${plain}"
    systemctl stop x-ui 2> /dev/null || rc-service x-ui stop 2> /dev/null

    if [[ ${cert_exists} -eq 0 ]]; then
        # issue the certificate
        ~/.acme.sh/acme.sh --set-default-ca --server letsencrypt --force
        [[ -n "${XUI_ACME_EMAIL:-}" ]] && ~/.acme.sh/acme.sh --register-account -m "${XUI_ACME_EMAIL}" > /dev/null 2>&1
        ~/.acme.sh/acme.sh --issue -d ${domain} $(acme_listen_flag) --standalone --httpport ${WebPort} --force
        if [ $? -ne 0 ]; then
            echo -e "${red}Issuing certificate failed, please check logs.${plain}"
            rm -rf ~/.acme.sh/${domain} ~/.acme.sh/${domain}_ecc
            systemctl start x-ui 2> /dev/null || rc-service x-ui start 2> /dev/null
            return 1
        else
            echo -e "${green}Issuing certificate succeeded, installing certificates...${plain}"
        fi
    else
        echo -e "${green}Using existing certificate, installing certificates...${plain}"
    fi

    # Setup reload command
    reloadCmd="systemctl restart x-ui || rc-service x-ui restart"
    echo -e "${green}Default --reloadcmd for ACME is: ${yellow}systemctl restart x-ui || rc-service x-ui restart${plain}"
    echo -e "${green}This command will run on every certificate issue and renew.${plain}"
    if [[ "$NONINTERACTIVE" == "1" ]]; then
        setReloadcmd="n"
    else
        read -rp "Would you like to modify --reloadcmd for ACME? (y/n): " setReloadcmd
    fi
    if [[ "$setReloadcmd" == "y" || "$setReloadcmd" == "Y" ]]; then
        echo -e "\n${green}\t1.${plain} Preset: systemctl reload nginx ; systemctl restart x-ui"
        echo -e "${green}\t2.${plain} Input your own command"
        echo -e "${green}\t0.${plain} Keep default reloadcmd"
        read -rp "Choose an option: " choice
        case "$choice" in
            1)
                echo -e "${green}Reloadcmd is: systemctl reload nginx ; systemctl restart x-ui${plain}"
                reloadCmd="systemctl reload nginx ; systemctl restart x-ui"
                ;;
            2)
                echo -e "${yellow}It's recommended to put x-ui restart at the end${plain}"
                read -rp "Please enter your custom reloadcmd: " reloadCmd
                echo -e "${green}Reloadcmd is: ${reloadCmd}${plain}"
                ;;
            *)
                echo -e "${green}Keeping default reloadcmd${plain}"
                ;;
        esac
    fi

    # install the certificate
    local installOutput=""
    installOutput=$(~/.acme.sh/acme.sh --installcert --force -d ${domain} \
        --key-file /root/cert/${domain}/privkey.pem \
        --fullchain-file /root/cert/${domain}/fullchain.pem --reloadcmd "${reloadCmd}" 2>&1)
    local installRc=$?
    echo "${installOutput}"

    local installWroteFiles=0
    if echo "${installOutput}" | grep -q "Installing key to:" && echo "${installOutput}" | grep -q "Installing full chain to:"; then
        installWroteFiles=1
    fi

    if [[ -f "/root/cert/${domain}/privkey.pem" && -f "/root/cert/${domain}/fullchain.pem" && (${installRc} -eq 0 || ${installWroteFiles} -eq 1) ]]; then
        echo -e "${green}Installing certificate succeeded, enabling auto renew...${plain}"
    else
        echo -e "${red}Installing certificate failed, exiting.${plain}"
        if [[ ${cert_exists} -eq 0 ]]; then
            rm -rf ~/.acme.sh/${domain} ~/.acme.sh/${domain}_ecc
        fi
        systemctl start x-ui 2> /dev/null || rc-service x-ui start 2> /dev/null
        return 1
    fi

    # enable auto-renew
    ~/.acme.sh/acme.sh --upgrade --auto-upgrade
    if [ $? -ne 0 ]; then
        echo -e "${yellow}Auto renew setup had issues, certificate details:${plain}"
        ls -lah /root/cert/${domain}/
        # Secure permissions: private key readable only by owner
        chmod 600 $certPath/privkey.pem 2> /dev/null
        chmod 644 $certPath/fullchain.pem 2> /dev/null
    else
        echo -e "${green}Auto renew succeeded, certificate details:${plain}"
        ls -lah /root/cert/${domain}/
        # Secure permissions: private key readable only by owner
        chmod 600 $certPath/privkey.pem 2> /dev/null
        chmod 644 $certPath/fullchain.pem 2> /dev/null
    fi

    # start panel
    systemctl start x-ui 2> /dev/null || rc-service x-ui start 2> /dev/null

    # Prompt user to set panel paths after successful certificate installation
    if [[ "$NONINTERACTIVE" == "1" ]]; then
        setPanel="y"
    else
        read -rp "Would you like to set this certificate for the panel? (y/n): " setPanel
    fi
    if [[ "$setPanel" == "y" || "$setPanel" == "Y" ]]; then
        local webCertFile="/root/cert/${domain}/fullchain.pem"
        local webKeyFile="/root/cert/${domain}/privkey.pem"

        if [[ -f "$webCertFile" && -f "$webKeyFile" ]]; then
            ${xui_folder}/x-ui cert -webCert "$webCertFile" -webCertKey "$webKeyFile"
            echo -e "${green}Certificate paths set for the panel${plain}"
            echo -e "${green}Certificate File: $webCertFile${plain}"
            echo -e "${green}Private Key File: $webKeyFile${plain}"
            echo ""
            echo -e "${green}Access URL: https://${domain}:${existing_port}/${existing_webBasePath}${plain}"
            echo -e "${yellow}Panel will restart to apply SSL certificate...${plain}"
            systemctl restart x-ui 2> /dev/null || rc-service x-ui restart 2> /dev/null
        else
            echo -e "${red}Error: Certificate or private key file not found for domain: $domain.${plain}"
        fi
    else
        echo -e "${yellow}Skipping panel path setting.${plain}"
    fi

    return 0
}

# Reusable interactive SSL setup (domain or IP)
# Sets global `SSL_HOST` to the chosen domain/IP for Access URL usage
prompt_and_setup_ssl() {
    local panel_port="$1"
    local web_base_path="$2"
    local server_ip="$3"

    local ssl_choice=""
    SSL_SCHEME="https"

    echo -e "${yellow}Choose SSL certificate setup method:${plain}"
    echo -e "${green}1.${plain} Let's Encrypt for Domain (90-day validity, auto-renews)"
    echo -e "${green}2.${plain} Let's Encrypt for IP Address (6-day validity, auto-renews)"
    echo -e "${green}3.${plain} Custom SSL Certificate (Path to existing files)"
    echo -e "${green}4.${plain} Skip SSL (advanced — behind reverse proxy / SSH tunnel only)"
    echo -e "${blue}Note:${plain} Options 1 & 2 require port 80 open. Option 3 requires manual paths."
    echo -e "${blue}Note:${plain} Option 4 serves the panel over plain HTTP — only safe behind nginx/Caddy or an SSH tunnel."
    if [[ "$NONINTERACTIVE" == "1" ]]; then
        case "${XUI_SSL_MODE:-none}" in
            domain) ssl_choice="1" ;;
            ip) ssl_choice="2" ;;
            none | "") ssl_choice="4" ;;
            *)
                echo -e "${yellow}Unknown XUI_SSL_MODE='${XUI_SSL_MODE}', defaulting to none (HTTP).${plain}"
                ssl_choice="4"
                ;;
        esac
    else
        read -rp "Choose an option (default 2 for IP): " ssl_choice
        ssl_choice="${ssl_choice// /}" # Trim whitespace

        # Default to 2 (IP cert) if input is empty or invalid (not 1, 3 or 4)
        if [[ "$ssl_choice" != "1" && "$ssl_choice" != "3" && "$ssl_choice" != "4" ]]; then
            ssl_choice="2"
        fi
    fi

    case "$ssl_choice" in
        1)
            # User chose Let's Encrypt domain option
            echo -e "${green}Using Let's Encrypt for domain certificate...${plain}"
            if ssl_cert_issue; then
                local cert_domain="${SSL_ISSUED_DOMAIN}"
                if [[ -z "${cert_domain}" ]]; then
                    cert_domain=$(~/.acme.sh/acme.sh --list 2> /dev/null | tail -1 | awk '{print $1}')
                fi

                if [[ -n "${cert_domain}" ]]; then
                    SSL_HOST="${cert_domain}"
                    echo -e "${green}✓ SSL certificate configured successfully with domain: ${cert_domain}${plain}"
                else
                    echo -e "${yellow}SSL setup may have completed, but domain extraction failed${plain}"
                    SSL_HOST="${server_ip}"
                fi
            else
                echo -e "${red}SSL certificate setup failed for domain mode.${plain}"
                SSL_HOST="${server_ip}"
            fi
            ;;
        2)
            # User chose Let's Encrypt IP certificate option
            echo -e "${green}Using Let's Encrypt for IP certificate (shortlived profile)...${plain}"

            # Confirm the auto-detected IP before issuing for it: with asymmetric
            # routing / multi-WAN the echo services can return a transit address.
            if [[ "$NONINTERACTIVE" != "1" ]]; then
                local ip_confirm=""
                read -rp "Is ${server_ip} the correct incoming public IPv4 address for this server? [Default y]: " ip_confirm
                if [[ -n "$ip_confirm" && "$ip_confirm" != "y" && "$ip_confirm" != "Y" ]]; then
                    server_ip=""
                    while [[ -z "$server_ip" ]]; do
                        read -rp "Please enter your server's public IPv4 address: " server_ip
                        server_ip="${server_ip// /}"
                    if ! ip_ssl_ipv4 "$server_ip"; then
                            echo -e "${red}Invalid IPv4 address. Please try again.${plain}"
                            server_ip=""
                        fi
                    done
                fi
            fi

            local ipv6_addr
            if ! ip_ssl_ipv4 "$server_ip"; then
                echo -e "${red}✗ IP certificate setup failed. Provide a valid public IPv4 address in the x-ui menu.${plain}"
                SSL_HOST="${server_ip}"
            elif ! ipv6_addr=$(ip_ssl_select_ipv6 "$((1 - NONINTERACTIVE))" "${XUI_SSL_IPV6:-}"); then
                # A refused address neither shrinks the requested certificate nor aborts the install.
                echo -e "${red}✗ IP certificate setup failed. Correct XUI_SSL_IPV6, then issue it from the x-ui menu.${plain}"
                SSL_HOST="${server_ip}"
            else
                # Stop panel if running (port 80 needed)
                if [[ $release == "alpine" ]]; then
                    rc-service x-ui stop > /dev/null 2>&1
                else
                    systemctl stop x-ui > /dev/null 2>&1
                fi

                if setup_ip_certificate "${server_ip}" "${ipv6_addr}"; then
                    SSL_HOST="${server_ip}"
                    echo -e "${green}✓ Let's Encrypt IP certificate configured successfully${plain}"
                else
                    echo -e "${red}✗ IP certificate setup failed. Please check port 80 on both selected addresses.${plain}"
                    SSL_HOST="${server_ip}"
                fi
            fi
            ;;
        3)
            # User chose Custom Paths (User Provided) option
            echo -e "${green}Using custom existing certificate...${plain}"
            local custom_cert=""
            local custom_key=""
            local custom_domain=""

            # 3.1 Request Domain to compose Panel URL later
            read -rp "Please enter domain name certificate issued for: " custom_domain
            custom_domain="${custom_domain// /}" # Remove spaces

            # 3.2 Loop for Certificate Path
            while true; do
                read -rp "Input certificate path (keywords: .crt / fullchain): " custom_cert
                # Strip quotes if present
                custom_cert=$(echo "$custom_cert" | tr -d '"' | tr -d "'")

                if [[ -f "$custom_cert" && -r "$custom_cert" && -s "$custom_cert" ]]; then
                    break
                elif [[ ! -f "$custom_cert" ]]; then
                    echo -e "${red}Error: File does not exist! Try again.${plain}"
                elif [[ ! -r "$custom_cert" ]]; then
                    echo -e "${red}Error: File exists but is not readable (check permissions)!${plain}"
                else
                    echo -e "${red}Error: File is empty!${plain}"
                fi
            done

            # 3.3 Loop for Private Key Path
            while true; do
                read -rp "Input private key path (keywords: .key / privatekey): " custom_key
                # Strip quotes if present
                custom_key=$(echo "$custom_key" | tr -d '"' | tr -d "'")

                if [[ -f "$custom_key" && -r "$custom_key" && -s "$custom_key" ]]; then
                    break
                elif [[ ! -f "$custom_key" ]]; then
                    echo -e "${red}Error: File does not exist! Try again.${plain}"
                elif [[ ! -r "$custom_key" ]]; then
                    echo -e "${red}Error: File exists but is not readable (check permissions)!${plain}"
                else
                    echo -e "${red}Error: File is empty!${plain}"
                fi
            done

            # 3.4 Apply Settings via x-ui binary
            ${xui_folder}/x-ui cert -webCert "$custom_cert" -webCertKey "$custom_key" > /dev/null 2>&1

            # Set SSL_HOST for composing Panel URL
            if [[ -n "$custom_domain" ]]; then
                SSL_HOST="$custom_domain"
            else
                SSL_HOST="${server_ip}"
            fi

            echo -e "${green}✓ Custom certificate paths applied.${plain}"
            echo -e "${yellow}Note: You are responsible for renewing these files externally.${plain}"

            # A failed restart is an ordinary (1) failure; 2 is reserved for the loopback bind below.
            systemctl restart x-ui > /dev/null 2>&1 || rc-service x-ui restart > /dev/null 2>&1 || return 1
            ;;
        4)
            echo ""
            echo -e "${red}⚠ Panel will be installed WITHOUT SSL/TLS.${plain}"
            echo -e "${yellow}Login credentials and cookies will travel as plain HTTP.${plain}"
            echo -e "${yellow}Only safe when:${plain}"
            echo -e "${yellow}  • A reverse proxy (nginx, Caddy, Traefik) terminates TLS for you, or${plain}"
            echo -e "${yellow}  • You access the panel exclusively via SSH tunnel${plain}"
            echo ""

            SSL_SCHEME="http"
            SSL_HOST="${server_ip}"

            local bind_local=""
            if [[ "$NONINTERACTIVE" == "1" ]]; then
                # Cloud images must stay reachable on their public interface.
                bind_local="n"
            else
                read -rp "Bind the panel to 127.0.0.1 only? (recommended — forces SSH tunnel / reverse-proxy access) [y/N]: " bind_local
            fi
            if [[ "$bind_local" == "y" || "$bind_local" == "Y" ]]; then
                local listen_output listen_status=0
                listen_output=$("${xui_folder}/x-ui" setting -listenIP "127.0.0.1" 2>&1) || listen_status=$?
                if [[ "$listen_status" != 0 ]] || ! grep -Fxq "listen 127.0.0.1 set successfully" <<< "$listen_output"; then
                    printf '%s\n' "$listen_output"
                    echo -e "${red}Failed to set the panel listen IP to 127.0.0.1, so installation stops here with the x-ui service stopped. Fix the error above, then rerun the installer.${plain}" >&2
                    # 2, not 1: a failed certificate (1) must not abort the install; this must.
                    return 2
                fi
                SSL_HOST="127.0.0.1"
                echo -e "${green}✓ Panel listen IP set to 127.0.0.1. Direct public access is closed once the service starts; a reverse proxy can still expose it.${plain}"
                echo ""
                echo -e "${green}SSH Port Forwarding — open the panel from your local machine via:${plain}"
                echo -e "  Standard SSH command:"
                echo -e "  ${yellow}ssh -L 2222:127.0.0.1:${panel_port} root@${server_ip}${plain}"
                echo -e "  If using an SSH key:"
                echo -e "  ${yellow}ssh -i <sshkeypath> -L 2222:127.0.0.1:${panel_port} root@${server_ip}${plain}"
                echo -e "  Then open in your browser:"
                echo -e "  ${yellow}http://localhost:2222/${web_base_path}${plain}"
                echo ""
                echo -e "${yellow}Alternative: point a reverse proxy (nginx/Caddy) at 127.0.0.1:${panel_port} and let it terminate TLS.${plain}"
            else
                echo -e "${yellow}Panel will listen on all interfaces over plain HTTP. Make sure something else is terminating TLS in front of it.${plain}"
            fi

            systemctl restart x-ui > /dev/null 2>&1 || rc-service x-ui restart > /dev/null 2>&1
            echo -e "${green}✓ SSL setup skipped.${plain}"
            ;;
        *)
            echo -e "${red}Invalid option. Skipping SSL setup.${plain}"
            SSL_HOST="${server_ip}"
            ;;
    esac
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

# On an existing server, ensure PostgreSQL is installed, tuned, and any existing
# SQLite database is backed up and migrated before config_after_install / x-ui migrate.
ensure_postgres_for_existing_install() {
    local env_file db_folder sqlite_db
    env_file=$(xui_env_file_path)
    db_folder="${XUI_DB_FOLDER:-/etc/x-ui}"
    sqlite_db="${db_folder%/}/x-ui.db"

    if [[ "${XUI_DB_TYPE:-}" == "postgres" && -n "${XUI_DB_DSN:-}" ]]; then
        echo -e "${green}PostgreSQL backend already configured (${env_file}). Applying tuning...${plain}"
        tune_postgres_local || true
        return 0
    fi

    # Fresh install (no existing SQLite DB): let config_after_install handle full setup.
    [[ -f "$sqlite_db" ]] || return 0

    echo -e "${yellow}Existing SQLite installation detected (${sqlite_db}) — migrating to PostgreSQL...${plain}"
    local env_backup=""
    if [[ -f "$env_file" ]]; then
        env_backup="${env_file}.pre-pg-backup.$(date +%Y%m%d-%H%M%S)"
        cp -a "$env_file" "$env_backup"
    fi

    local pg_dsn="${PREBUILT_PG_DSN:-${XUI_DB_DSN:-}}"
    if [[ -z "$pg_dsn" ]]; then
        pg_dsn=$(install_postgres_local) || {
            echo -e "${red}ERROR: Automatic PostgreSQL installation failed; SQLite database was left untouched.${plain}" >&2
            exit 1
        }
    fi

    local db_backup="${sqlite_db}.pre-pg-backup.$(date +%Y%m%d-%H%M%S)"
    echo -e "${green}Backing up SQLite database to ${db_backup}...${plain}"
    cp -a "$sqlite_db" "$db_backup" || {
        echo -e "${red}ERROR: Failed to back up ${sqlite_db}.${plain}" >&2
        exit 1
    }
    [[ -f "${sqlite_db}-wal" ]] && cp -a "${sqlite_db}-wal" "${db_backup}-wal" 2> /dev/null || true
    [[ -f "${sqlite_db}-shm" ]] && cp -a "${sqlite_db}-shm" "${db_backup}-shm" 2> /dev/null || true

    echo -e "${green}Migrating SQLite (${sqlite_db}) -> PostgreSQL...${plain}"
    if ! pg_ensure_dsn_ready "$pg_dsn"; then
        if [[ -n "$env_backup" && -f "$env_backup" ]]; then
            cp -a "$env_backup" "$env_file"
        fi
        if [[ "${xui_was_running:-false}" == "true" ]]; then
            if [[ "$release" == "alpine" ]]; then
                rc-service x-ui start > /dev/null 2>&1 || true
            else
                systemctl start x-ui > /dev/null 2>&1 || true
            fi
        fi
        echo -e "${red}ERROR: PostgreSQL is unreachable before migration; original SQLite DB and backup (${db_backup}) are untouched.${plain}" >&2
        exit 1
    fi
    local migrate_out=""
    if ! migrate_out=$(env -u XUI_DB_TYPE -u XUI_DB_DSN "${xui_folder}/x-ui" migrate-db --src "$sqlite_db" --dsn "$pg_dsn" 2>&1); then
        [[ -n "$migrate_out" ]] && printf '%s\n' "$migrate_out" >&2
        if [[ -n "$env_backup" && -f "$env_backup" ]]; then
            cp -a "$env_backup" "$env_file"
        fi
        if [[ "${xui_was_running:-false}" == "true" ]]; then
            if [[ "$release" == "alpine" ]]; then
                rc-service x-ui start > /dev/null 2>&1 || true
            else
                systemctl start x-ui > /dev/null 2>&1 || true
            fi
        fi
        echo -e "${red}ERROR: SQLite -> PostgreSQL migration failed! Original SQLite DB and backup (${db_backup}) are untouched.${plain}" >&2
        exit 1
    fi
    [[ -n "$migrate_out" ]] && printf '%s\n' "$migrate_out"
    echo -e "${green}SQLite -> PostgreSQL migration succeeded (backup kept at ${db_backup}).${plain}"

    if ! write_xui_postgres_env "$env_file" "$pg_dsn"; then
        if [[ -n "$env_backup" && -f "$env_backup" ]]; then
            cp -a "$env_backup" "$env_file"
        fi
        echo -e "${red}ERROR: Failed to write PostgreSQL config to ${env_file}.${plain}" >&2
        exit 1
    fi

    export XUI_DB_TYPE=postgres
    export XUI_DB_DSN="${pg_dsn}"
    ensure_pg_client || true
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

config_after_install() {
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
    local existing_hasDefaultCredential=$(printf '%s\n' "$settings" | awk '/^hasDefaultCredential: / {print $2}')
    local existing_port=$(printf '%s\n' "$settings" | awk '/^port: / {print $2}')
    # Properly detect empty cert by checking if cert: line exists and has content after it
    local existing_cert=$(${xui_folder}/x-ui setting -getCert | grep 'cert:' | awk -F': ' '{print $2}' | tr -d '[:space:]')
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

    if [[ -z "$server_ip" ]]; then
        if [[ "$NONINTERACTIVE" == "1" ]]; then
            # Panel binds 0.0.0.0 regardless; the IP is only used to compose the
            # displayed access URL. Fall back to XUI_SERVER_IP or leave blank.
            server_ip="${XUI_SERVER_IP:-}"
        else
            echo -e "${yellow}Could not auto-detect server IP from any provider.${plain}"
            while [[ -z "$server_ip" ]]; do
                read -rp "Please enter your server's public IPv4 address: " server_ip
                server_ip="${server_ip// /}"
                if [[ ! "$server_ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                    echo -e "${red}Invalid IPv4 address. Please try again.${plain}"
                    server_ip=""
                fi
            done
        fi
    fi

    if [[ -z "$existing_webBasePath" ]]; then
        if [[ "$existing_hasDefaultCredential" == "true" ]]; then
            local config_webBasePath="${XUI_WEB_BASE_PATH:-$(gen_random_string 18)}"
            local config_username="${XUI_USERNAME:-$(gen_random_string 10)}"
            local config_password="${XUI_PASSWORD:-$(gen_random_string 10)}"
            local config_port=""

            local db_label="PostgreSQL"
            local db_choice="2"
            echo ""
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${green}     Database Setup (PostgreSQL)           ${plain}"
            echo -e "${green}═══════════════════════════════════════════${plain}"
            if true; then
                local xui_env_file
                xui_env_file=$(xui_env_file_path)

                local xui_dsn=""
                local pg_mode=""
                local pg_local_installed=0
                while [[ -z "$xui_dsn" ]]; do
                    if [[ -n "${XUI_DB_DSN:-}" ]]; then
                        xui_dsn="${XUI_DB_DSN}"
                        db_label="PostgreSQL (external)"
                        break
                    fi
                    if [[ "$NONINTERACTIVE" == "1" ]]; then
                        echo -e "${yellow}Installing PostgreSQL locally (non-interactive)...${plain}"
                        local pg_cred_file
                        pg_cred_file=$(mktemp 2> /dev/null) || pg_cred_file=$(mktemp -t x-ui-pg-creds.XXXXXXXX)
                        if [[ -n "${pg_cred_file}" ]] && xui_dsn=$(PG_CRED_FILE="${pg_cred_file}" install_postgres_local); then
                            pg_local_installed=1
                            if [[ -r "${pg_cred_file}" ]]; then
                                # shellcheck disable=SC1090
                                source "${pg_cred_file}"
                            fi
                            rm -f "${pg_cred_file}"
                            db_label="PostgreSQL (${PG_USER}@${PG_HOST}:${PG_PORT}/${PG_DB})"
                            break
                        fi
                        rm -f "${pg_cred_file}"
                        echo -e "${red}PostgreSQL installation failed in non-interactive mode; aborting.${plain}"
                        echo -e "${yellow}Set XUI_DB_DSN to use an existing PostgreSQL server.${plain}"
                        exit 1
                    fi
                    echo -e "${yellow}Installing and tuning PostgreSQL locally for high-scale operation...${plain}"
                    local pg_cred_file
                    pg_cred_file=$(mktemp 2> /dev/null) || pg_cred_file=$(mktemp -t x-ui-pg-creds.XXXXXXXX)
                    if [[ -z "${pg_cred_file}" ]]; then
                        echo -e "${red}Failed to create temporary credentials file.${plain}"
                        exit 1
                    fi
                    if xui_dsn=$(PG_CRED_FILE="${pg_cred_file}" install_postgres_local); then
                        pg_local_installed=1
                        if [[ -r "${pg_cred_file}" ]]; then
                            # shellcheck disable=SC1090
                            source "${pg_cred_file}"
                        fi
                        rm -f "${pg_cred_file}"
                        db_label="PostgreSQL (${PG_USER}@${PG_HOST}:${PG_PORT}/${PG_DB})"
                    else
                        rm -f "${pg_cred_file}"
                        echo ""
                        echo -e "${red}Local PostgreSQL installation failed.${plain}"
                        echo -e "  1) Retry local PostgreSQL install"
                        echo -e "  2) Enter an external PostgreSQL DSN"
                        echo -e "  3) Abort install"
                        read -rp "Choose [1]: " pg_fail
                        pg_fail="${pg_fail:-1}"
                        case "$pg_fail" in
                            2)
                                while [[ -z "$xui_dsn" ]]; do
                                    read -rp "Enter PostgreSQL DSN (postgres://user:pass@host:port/dbname?sslmode=disable): " xui_dsn
                                    xui_dsn="${xui_dsn// /}"
                                done
                                db_label="PostgreSQL (external)"
                                ;;
                            3)
                                echo -e "${red}Install aborted.${plain}"
                                exit 1
                                ;;
                            *) xui_dsn="" ;;
                        esac
                    fi
                done
                if [[ -n "$xui_dsn" ]]; then
                    install -d -m 755 "$(dirname "$xui_env_file")"
                    umask 077
                    cat > "$xui_env_file" << EOF
XUI_DB_TYPE=postgres
XUI_DB_DSN=${xui_dsn}
EOF
                    chmod 600 "$xui_env_file"
                    umask 022
                    export XUI_DB_TYPE=postgres
                    export XUI_DB_DSN="${xui_dsn}"
                    ensure_pg_client || echo -e "${yellow}⚠ Could not install pg_dump/pg_restore. In-panel database backup/restore will be unavailable until you install the postgresql-client package.${plain}"
                fi
            fi

            config_port=$(select_panel_port) || exit 1

            local settings_output settings_status=0
            settings_output=$("${xui_folder}/x-ui" setting -username "${config_username}" -password "${config_password}" -port "${config_port}" -webBasePath "${config_webBasePath}" 2>&1) || settings_status=$?
            printf '%s\n' "$settings_output"
            # Released CLIs may print a settings/database error and still exit 0.
            # Require all three existing success messages before claiming success.
            if [[ "$settings_status" != 0 ]] ||
                ! grep -Fxq "Port set successfully: ${config_port}" <<< "$settings_output" ||
                ! grep -Fxq 'Username and password updated successfully' <<< "$settings_output" ||
                ! grep -Fxq 'Base URI path set successfully' <<< "$settings_output"; then
                echo 'Failed to configure panel settings; installation aborted.' >&2
                exit 1
            fi

            echo ""
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${green}     SSL Certificate Setup (RECOMMENDED)   ${plain}"
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${yellow}SSL is strongly recommended. Skip only if a reverse proxy${plain}"
            echo -e "${yellow}or SSH tunnel handles TLS for you.${plain}"
            echo -e "${yellow}Let's Encrypt now supports both domains and IP addresses!${plain}"
            echo ""

            prompt_and_setup_ssl "${config_port}" "${config_webBasePath}" "${server_ip}" || [[ $? != 2 ]] || return 2

            # Retrieve the API token for display
            local config_apiToken=$(${xui_folder}/x-ui setting -getApiToken | grep -Eo 'apiToken: .+' | awk '{print $2}')

            # Display final credentials and access information
            echo ""
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${green}     Panel Installation Complete!         ${plain}"
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${green}Username:    ${config_username}${plain}"
            echo -e "${green}Password:    ${config_password}${plain}"
            echo -e "${green}Port:        ${config_port}${plain}"
            echo -e "${green}WebBasePath: ${config_webBasePath}${plain}"
            echo -e "${green}Database:    ${db_label}${plain}"
            echo -e "${green}Access URL:  ${SSL_SCHEME}://${SSL_HOST}:${config_port}/${config_webBasePath}${plain}"
            echo -e "${green}API Token:   ${config_apiToken}${plain}"
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${yellow}⚠ IMPORTANT: Save these credentials securely!${plain}"
            if [[ "$SSL_SCHEME" == "https" ]]; then
                echo -e "${yellow}⚠ SSL Certificate: Enabled and configured${plain}"
            else
                echo -e "${yellow}⚠ SSL Certificate: Skipped — panel is HTTP-only. Use a reverse proxy or SSH tunnel.${plain}"
            fi

            if [[ "$db_choice" == "2" ]]; then
                echo ""
                echo -e "${green}PostgreSQL backup & restore is built into the panel:${plain}"
                echo -e "  ${blue}${SSL_SCHEME}://${SSL_HOST}:${config_port}/${config_webBasePath}${plain} → Backup & Restore"
                echo -e "${yellow}  Back Up downloads a pg_dump .dump file; Restore reloads it via pg_restore.${plain}"
            fi

            if [[ "$db_choice" == "2" && "$pg_local_installed" == "1" ]]; then
                echo ""
                echo -e "${green}═══════════════════════════════════════════${plain}"
                echo -e "${green}     PostgreSQL Credentials               ${plain}"
                echo -e "${green}═══════════════════════════════════════════${plain}"
                echo -e "${green}DB Name:    ${PG_DB}${plain}"
                echo -e "${green}Username:   ${PG_USER}${plain}"
                echo -e "${green}Password:   ${PG_PASS}${plain}"
                echo -e "${green}Host:       ${PG_HOST}${plain}"
                echo -e "${green}Port:       ${PG_PORT}${plain}"
                echo -e "${green}DSN:        ${xui_dsn}${plain}"
                echo -e "${green}Env file:   ${xui_env_file}${plain}"
                echo -e "${green}-------------------------------------------${plain}"
                echo -e "${green}Connect from this server:${plain}"
                echo -e "  ${blue}sudo -u postgres psql -d ${PG_DB}${plain}      (as the postgres superuser)"
                echo -e "  ${blue}PGPASSWORD='${PG_PASS}' psql -h ${PG_HOST} -p ${PG_PORT} -U ${PG_USER} -d ${PG_DB}${plain}"
                echo -e "${green}═══════════════════════════════════════════${plain}"
                echo -e "${yellow}⚠ The panel reads these credentials from ${xui_env_file}.${plain}"
                echo -e "${yellow}⚠ Save the password — it is not stored anywhere else in plain text.${plain}"
                unset PG_USER PG_PASS PG_HOST PG_PORT PG_DB
            fi

            # Persist a machine-parseable credentials file for cloud-init / MOTD.
            : "${SSL_SCHEME:=https}"
            : "${SSL_HOST:=${server_ip}}"
            local db_type_out="sqlite"
            [[ "$db_choice" == "2" ]] && db_type_out="postgres"
            write_install_result "${config_username}" "${config_password}" "${config_port}" \
                "${config_webBasePath}" "${SSL_SCHEME}" "${SSL_HOST}" "${config_apiToken}" "${db_type_out}"
        else
            local config_webBasePath=$(gen_random_string 18)
            echo -e "${yellow}WebBasePath is missing or set to root. Generating a new one...${plain}"
            ${xui_folder}/x-ui setting -webBasePath "${config_webBasePath}"
            echo -e "${green}New WebBasePath: ${config_webBasePath}${plain}"

            # If the panel is already installed but no certificate is configured, prompt for SSL now
            if [[ -z "${existing_cert}" ]]; then
                echo ""
                echo -e "${green}═══════════════════════════════════════════${plain}"
                echo -e "${green}     SSL Certificate Setup (RECOMMENDED)   ${plain}"
                echo -e "${green}═══════════════════════════════════════════${plain}"
                echo -e "${yellow}Let's Encrypt now supports both domains and IP addresses!${plain}"
                echo ""
                prompt_and_setup_ssl "${existing_port}" "${config_webBasePath}" "${server_ip}" || [[ $? != 2 ]] || return 2
                echo -e "${green}Access URL:  ${SSL_SCHEME}://${SSL_HOST}:${existing_port}/${config_webBasePath}${plain}"
            else
                # If a cert already exists, just show the access URL
                echo -e "${green}Access URL: https://${server_ip}:${existing_port}/${config_webBasePath}${plain}"
            fi
        fi
    else
        if [[ "$existing_hasDefaultCredential" == "true" ]]; then
            local config_username="${XUI_USERNAME:-$(gen_random_string 10)}"
            local config_password="${XUI_PASSWORD:-$(gen_random_string 10)}"

            echo -e "${yellow}Default credentials detected. Security update required...${plain}"
            ${xui_folder}/x-ui setting -username "${config_username}" -password "${config_password}"
            echo -e "Generated new random login credentials:"
            echo -e "###############################################"
            echo -e "${green}Username: ${config_username}${plain}"
            echo -e "${green}Password: ${config_password}${plain}"
            echo -e "###############################################"

            # Persist a machine-parseable credentials file for cloud-init / MOTD.
            local config_apiToken
            config_apiToken=$(${xui_folder}/x-ui setting -getApiToken | grep -Eo 'apiToken: .+' | awk '{print $2}')
            : "${SSL_SCHEME:=https}"
            : "${SSL_HOST:=${server_ip}}"
            write_install_result "${config_username}" "${config_password}" "${existing_port}" \
                "${existing_webBasePath}" "${SSL_SCHEME}" "${SSL_HOST}" "${config_apiToken}" "${XUI_DB_TYPE:-sqlite}"
        else
            echo -e "${green}Username, Password, and WebBasePath are properly set.${plain}"
        fi

        # Existing install: if no cert configured, prompt user for SSL setup
        # Properly detect empty cert by checking if cert: line exists and has content after it
        existing_cert=$(${xui_folder}/x-ui setting -getCert | grep 'cert:' | awk -F': ' '{print $2}' | tr -d '[:space:]')
        if [[ -z "$existing_cert" ]]; then
            echo ""
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${green}     SSL Certificate Setup (RECOMMENDED)   ${plain}"
            echo -e "${green}═══════════════════════════════════════════${plain}"
            echo -e "${yellow}Let's Encrypt now supports both domains and IP addresses!${plain}"
            echo ""
            prompt_and_setup_ssl "${existing_port}" "${existing_webBasePath}" "${server_ip}" || [[ $? != 2 ]] || return 2
            echo -e "${green}Access URL:  ${SSL_SCHEME}://${SSL_HOST}:${existing_port}/${existing_webBasePath}${plain}"
        else
            echo -e "${green}SSL certificate already configured. No action needed.${plain}"
        fi
    fi
    return 0 # only the explicit loopback failure above may return 2
}

xui_env_file_path() {
    case "$release" in
        ubuntu | debian | armbian) printf '/etc/default/x-ui\n' ;;
        arch | manjaro | parch | alpine) printf '/etc/conf.d/x-ui\n' ;;
        *) printf '/etc/sysconfig/x-ui\n' ;;
    esac
}

load_xui_env() {
    local envfile="${1:-}"
    [[ -n "$envfile" ]] || envfile=$(xui_env_file_path)
    if [[ -r "$envfile" ]]; then
        set -a
        # shellcheck disable=SC1090
        source "$envfile"
        set +a
    fi
}

# Delegate only to releases that can honor and persist the administrator's choice.
setup_fail2ban() {
    if [[ ! -x /usr/bin/x-ui ]] || ! grep -Fq 'setup_fail2ban_for_lifecycle()' /usr/bin/x-ui; then
        echo -e "${yellow}This release does not support the persistent IP Limit setup policy. Skipping automatic setup.${plain}"
        return 0
    fi
    if ! /usr/bin/x-ui setup-fail2ban "${1:-install}"; then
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

    load_xui_env "$env_file"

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
        curl -fLRo "$temp_file" "$source" > /dev/null 2>&1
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

gh_curl_cmd=(curl)
resolve_github_curl_proxy() {
    gh_curl_cmd=(curl)
    local probe_url="https://github.com/MaNixBlacks/x-ui/releases/latest"
    if [[ -n "${XUI_UPDATE_PROXY:-}" ]]; then
        if curl -fsSIL --connect-timeout 6 --max-time 12 --proxy "${XUI_UPDATE_PROXY}" -o /dev/null "$probe_url" 2> /dev/null; then
            gh_curl_cmd=(curl --proxy "${XUI_UPDATE_PROXY}")
            return 0
        fi
    fi
    if curl -fsSIL --connect-timeout 6 --max-time 10 -o /dev/null "$probe_url" 2> /dev/null; then
        return 0
    fi
    local proxy_url
    while IFS= read -r proxy_url; do
        [[ -n "$proxy_url" ]] || continue
        if curl -fsSIL --connect-timeout 6 --max-time 12 --proxy "$proxy_url" -o /dev/null "$probe_url" 2> /dev/null; then
            XUI_UPDATE_PROXY="$proxy_url"
            export XUI_UPDATE_PROXY
            gh_curl_cmd=(curl --proxy "$proxy_url")
            echo -e "${yellow}GitHub unreachable directly; using Xray outbound proxy: ${proxy_url}${plain}" >&2
            return 0
        fi
    done < <(collect_xray_proxy_outbounds)
    return 0
}

# resolve_latest_tag prints the latest stable release tag. It prefers the web
# releases/latest redirect, which is not subject to the unauthenticated API's
# 60 req/h-per-IP limit that trips shared CI/CGNAT addresses (the install then
# fails with "Failed to fetch x-ui version"), and falls back to the API.
resolve_latest_tag() {
    local url tag
    url=$("${gh_curl_cmd[@]}" -sSLI -o /dev/null -w '%{url_effective}' --retry 5 --retry-delay 3 --connect-timeout 15 --max-time 60 "https://github.com/MaNixBlacks/x-ui/releases/latest" 2>/dev/null)
    tag=${url##*/tag/}
    if [[ "$tag" != "$url" && -n "$tag" && "$tag" != "latest" ]]; then
        echo "$tag"
        return 0
    fi
    "${gh_curl_cmd[@]}" -Ls --retry 5 --retry-delay 3 --connect-timeout 15 --max-time 60 "https://api.github.com/repos/MaNixBlacks/x-ui/releases/latest" | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p'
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
    code=$("${gh_curl_cmd[@]}" -sL --retry 3 --retry-delay 3 --connect-timeout 15 --max-time 60 -o "${sums}" -w '%{http_code}' "${url}.sha256") || curl_rc=$?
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

# Older tags predate some of these files (x-ui.rc arrived in v2.8.4). Serving
# main's copy against an old binary is the mismatch this pinning exists to
# prevent, so probe before anything is stopped or removed and refuse the tag.
require_repo_files() {
    local ref="$1" name status
    shift
    [[ "${ref}" == "main" ]] && return 0
    for name in "$@"; do
        status=$("${gh_curl_cmd[@]}" -sIL --retry 3 --connect-timeout 15 -o /dev/null -w '%{http_code}' "https://raw.githubusercontent.com/MaNixBlacks/x-ui/${ref}/${name}")
        if [[ "${status}" != "200" ]]; then
            echo -e "${red}${name} is not available for ${ref} (HTTP ${status})${plain}"
            echo -e "${red}Install a release that ships it, or 'dev' for the rolling build. Your existing installation has not been touched.${plain}"
            exit 1
        fi
    done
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

# Staging and temporary downloads are disposable. A backup may be the only
# remaining copy of custom files, so retain it on every failed installation.
_cleanup_install_exit() {
    local code=$?
    [[ -z "${install_stage:-}" ]] || rm -rf -- "${install_stage}"
    [[ -z "${xui_script_temp:-}" ]] || rm -f -- "${xui_script_temp}"
    [[ -z "${xui_rc_temp:-}" ]] || rm -f -- "${xui_rc_temp}"
    if [[ "$code" -ne 0 ]]; then
        if [[ -n "${custom_bin_backup:-}" && -d "${custom_bin_backup}" ]]; then
            echo -e "${yellow}Custom bin backup retained at ${custom_bin_backup}${plain}" >&2
        fi
        if [[ "${restore_old_service:-}" == "true" ]] &&
            { [[ "${backup_moving:-}" != "true" ]] ||
                [[ -d "${xui_folder}/bin" && ( -z "${custom_bin_backup:-}" || ( ! -e "${custom_bin_backup}/bin" && ! -L "${custom_bin_backup}/bin" ) ) ]]; }; then
            if [[ "$release" == "alpine" ]]; then
                rc-service x-ui start || echo "Failed to restart the previous x-ui service" >&2
            else
                systemctl start x-ui || echo "Failed to restart the previous x-ui service" >&2
            fi
        fi
    fi
}

install_x-ui() {
    load_xui_env
    xui_folder="$(normalize_xui_folder "${XUI_MAIN_FOLDER-$xui_folder}")" || {
        echo -e "${red}Invalid XUI_MAIN_FOLDER${plain}"
        exit 1
    }
    resolve_github_curl_proxy
    local install_parent
    install_parent="$(dirname "${xui_folder}")"
    cd "${install_parent}" || {
        echo -e "${red}Failed to enter install parent directory: ${install_parent}${plain}"
        exit 1
    }
    local fail2ban_mode=install
    if [[ -x "${xui_folder}/x-ui" ]]; then
        fail2ban_mode=update
    fi
    local archive
    install_stage=""
    custom_bin_backup=""
    xui_script_temp=""
    xui_rc_temp=""
    restore_old_service=false
    xui_was_running=false
    backup_moving=false
    trap _cleanup_install_exit EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    install_stage="$(mktemp -d "${install_parent}/.x-ui-install-stage.XXXXXX")" || {
        echo -e "${red}Failed to create install staging directory${plain}"
        exit 1
    }
    local dl_arch
    dl_arch="$(release_arch)"
    archive="${install_stage}/x-ui-linux-${dl_arch}.tar.gz"

    # Download resources
    if [ $# == 0 ]; then
        tag_version=$(resolve_latest_tag)
        if [[ -z "$tag_version" ]]; then
            echo -e "${red}Failed to fetch x-ui version, it may be due to GitHub API restrictions, please try it later${plain}"
            exit 1
        fi
        if [[ ! "$tag_version" =~ ^v?[0-9]{1,6}\.[0-9]{1,6}(\.[0-9]{1,6})?([.-][0-9A-Za-z.-]+)?$ ]]; then
            echo -e "${red}GitHub API returned an unexpected x-ui version: ${tag_version}${plain}"
            exit 1
        fi
        echo -e "Got x-ui latest version: ${tag_version} (package: ${dl_arch}), beginning the installation..."
        local url="https://github.com/MaNixBlacks/x-ui/releases/download/${tag_version}/x-ui-linux-${dl_arch}.tar.gz"
        if ! "${gh_curl_cmd[@]}" -fLR --retry 5 --retry-delay 3 --connect-timeout 15 --speed-limit 1 --speed-time 300 -o "${archive}" "${url}"; then
            if [[ "${dl_arch}" != "$(arch)" ]]; then
                echo -e "${yellow}Optimized ${dl_arch} package unavailable for ${tag_version}; falling back to $(arch)...${plain}"
                dl_arch="$(arch)"
                archive="${install_stage}/x-ui-linux-${dl_arch}.tar.gz"
                url="https://github.com/MaNixBlacks/x-ui/releases/download/${tag_version}/x-ui-linux-${dl_arch}.tar.gz"
                "${gh_curl_cmd[@]}" -fLR --retry 5 --retry-delay 3 --connect-timeout 15 --speed-limit 1 --speed-time 300 -o "${archive}" "${url}" || {
                    echo -e "${red}Downloading x-ui failed, please be sure that your server can access GitHub ${plain}"
                    exit 1
                }
            else
                echo -e "${red}Downloading x-ui failed, please be sure that your server can access GitHub ${plain}"
                exit 1
            fi
        fi
        if [[ ! -s "${archive}" ]]; then
            rm -f "${archive}"
            echo -e "${red}Downloaded x-ui release archive is empty${plain}"
            exit 1
        fi
        verify_release_checksum "${url}" "${archive}" "latest" || exit 1
    else
        tag_version=$1
        # The rolling dev channel ships under a fixed, non-semver tag that is
        # force-moved to the latest main commit on every push. Accept `dev` as a
        # convenient alias and skip the numeric floor check for it.
        if [[ "$tag_version" == "dev" || "$tag_version" == "dev-latest" ]]; then
            tag_version="dev-latest"
            echo -e "${yellow}Installing the rolling dev build (tag: dev-latest). This is a per-commit pre-release, not a stable version.${plain}"
        else
            tag_version_numeric=${tag_version#v}
            min_version="2.3.5"

            if [[ "$(printf '%s\n' "$min_version" "$tag_version_numeric" | sort -V | head -n1)" != "$min_version" ]]; then
                echo -e "${red}Please use a newer version (at least v2.3.5). Exiting installation.${plain}"
                exit 1
            fi
        fi

        url="https://github.com/MaNixBlacks/x-ui/releases/download/${tag_version}/x-ui-linux-${dl_arch}.tar.gz"
        echo -e "Beginning to install x-ui ${tag_version} (package: ${dl_arch})"
        if ! "${gh_curl_cmd[@]}" -fLR --retry 5 --retry-delay 3 --connect-timeout 15 --speed-limit 1 --speed-time 300 -o "${archive}" "${url}"; then
            if [[ "${dl_arch}" != "$(arch)" ]]; then
                echo -e "${yellow}Optimized ${dl_arch} package unavailable for ${tag_version}; falling back to $(arch)...${plain}"
                dl_arch="$(arch)"
                archive="${install_stage}/x-ui-linux-${dl_arch}.tar.gz"
                url="https://github.com/MaNixBlacks/x-ui/releases/download/${tag_version}/x-ui-linux-${dl_arch}.tar.gz"
                "${gh_curl_cmd[@]}" -fLR --retry 5 --retry-delay 3 --connect-timeout 15 --speed-limit 1 --speed-time 300 -o "${archive}" "${url}" || {
                    echo -e "${red}Download x-ui ${tag_version} failed, please check if the version exists ${plain}"
                    exit 1
                }
            else
                echo -e "${red}Download x-ui ${tag_version} failed, please check if the version exists ${plain}"
                exit 1
            fi
        fi
        if [[ ! -s "${archive}" ]]; then
            rm -f "${archive}"
            echo -e "${red}Downloaded x-ui release archive is empty${plain}"
            exit 1
        fi
        verify_release_checksum "${url}" "${archive}" "${tag_version}" || exit 1
    fi
    # x-ui.sh, x-ui.rc and the unit files must come from the same release as
    # the binary; only the rolling dev build tracks main.
    local script_ref="${tag_version}"
    if [[ "${tag_version}" == "dev-latest" ]]; then
        script_ref="main"
    fi
    # The unit files are only fetched when the release tarball lacks them, so
    # they are checked at that point instead of here.
    local required_files=("x-ui.sh")
    [[ $release == "alpine" ]] && required_files+=("x-ui.rc")
    require_repo_files "${script_ref}" "${required_files[@]}"
    xui_script_temp="/usr/bin/x-ui-temp.$$"
    rm -f "${xui_script_temp}"
    "${gh_curl_cmd[@]}" -fLRo "${xui_script_temp}" "https://raw.githubusercontent.com/MaNixBlacks/x-ui/${script_ref}/x-ui.sh"
    if [[ $? -ne 0 ]]; then
        rm -f "${xui_script_temp}" "${archive}"
        echo -e "${red}Failed to download x-ui.sh${plain}"
        exit 1
    fi
    if ! is_nonempty_regular_file "${xui_script_temp}"; then
        rm -f "${xui_script_temp}" "${archive}"
        echo -e "${red}Downloaded x-ui.sh is empty${plain}"
        exit 1
    fi

    # Extract and verify the release archive in a staging directory BEFORE
    # stopping or removing any existing installation, so a corrupt tarball
    # leaves the previous installation and its bin/ untouched.
    if ! tar -xzf "${archive}" -C "${install_stage}"; then
        rm -rf "${install_stage}" "${archive}" "${xui_script_temp}"
        echo -e "${red}Failed to extract the x-ui release archive -- the previous installation was left untouched${plain}"
        exit 1
    fi
    rm -f "${archive}"
    if [[ -L "${install_stage}/x-ui" || ! -d "${install_stage}/x-ui" ]] ||
        ! is_nonempty_regular_file "${install_stage}/x-ui/x-ui"; then
        echo -e "${red}Extracted release must contain a real x-ui directory and a nonempty regular x-ui binary -- the previous installation was left untouched${plain}"
        exit 1
    fi

    # If upgrading an existing SQLite install, install & tune PostgreSQL BEFORE
    # stopping x-ui so VPN users have zero downtime during apt-get / PG setup
    # and any apt failure leaves x-ui running untouched.
    PREBUILT_PG_DSN=""
    if [[ "${XUI_DB_TYPE:-}" != "postgres" && -z "${XUI_DB_DSN:-}" && -f "${XUI_DB_FOLDER:-/etc/x-ui}/x-ui.db" ]]; then
        echo -e "${yellow}Preparing local PostgreSQL while x-ui is still running...${plain}"
        PREBUILT_PG_DSN=$(install_postgres_local) || {
            echo -e "${red}ERROR: Automatic PostgreSQL installation failed; x-ui and SQLite were left running untouched.${plain}" >&2
            exit 1
        }
    fi

    # Stop x-ui service and remove old resources
    if [[ -e "${xui_folder}/" ]]; then
        if [[ $release == "alpine" ]]; then
            if rc-service x-ui status > /dev/null 2>&1; then
                restore_old_service=true
                xui_was_running=true
                rc-service x-ui stop || exit 1
            else
                rc-service x-ui stop
            fi
        else
            if systemctl is-active --quiet x-ui; then
                restore_old_service=true
                xui_was_running=true
                systemctl stop x-ui || exit 1
            else
                systemctl stop x-ui
            fi
        fi
        # Kill any leftover mtg (MTProto) sidecars. x-ui runs them outside its own
        # lifecycle, so on Linux a stale one can survive the stop and keep holding
        # an inbound port with an outdated secret, silently breaking new clients.
        # The freshly installed panel respawns a clean mtg per inbound on start.
        pkill -f 'mtg-linux-[^ ]* run ' > /dev/null 2>&1 || true
        pkill -f 'tuic-server.*-c .*bin/tuic/tuic_[0-9]+\.json' > /dev/null 2>&1 || true

        # bin/ is about to be replaced by the fresh staged tree below. Preserve
        # any admin-placed files (e.g. custom geoip/geosite files) via an atomic
        # rename on the same filesystem.
        if [[ -d "${xui_folder}/bin" ]]; then
            custom_bin_backup="$(mktemp -d "${install_parent}/x-ui-bin-backup.XXXXXX")" || exit 1
            if [[ -L "${xui_folder}/bin" ]]; then
                # Copy the linked directory contents before removing the old tree.
                if ! cp -a "${xui_folder}/bin/." "${custom_bin_backup}/bin"; then
                    echo -e "${red}Could not back up linked bin/; installation aborted${plain}"
                    exit 1
                fi
            else
                backup_moving=true
                if ! mv "${xui_folder}/bin" "${custom_bin_backup}/bin"; then
                    # A failed rename normally leaves the live tree intact.
                    if [[ -d "${xui_folder}/bin" && ! -e "${custom_bin_backup}/bin" && ! -L "${custom_bin_backup}/bin" ]]; then
                        rmdir "${custom_bin_backup}"
                        custom_bin_backup=""
                        backup_moving=false
                    else
                        restore_old_service=false
                    fi
                    echo -e "${red}Could not back up bin/; installation aborted${plain}"
                    exit 1
                fi
            fi
        fi
        restore_old_service=false
        if ! rm -rf -- "${xui_folder}"; then
            echo -e "${red}Could not remove the previous x-ui tree${plain}"
            exit 1
        fi
    fi
    if [[ -e "${xui_folder}" || -L "${xui_folder}" ]]; then
        echo -e "${red}Installation destination still exists: ${xui_folder}${plain}"
        exit 1
    fi

    if ! mv "${install_stage}/x-ui" "${xui_folder}"; then
        rm -rf "${install_stage}" "${xui_script_temp}"
        echo -e "${red}Failed to move staged x-ui tree into ${xui_folder}${plain}"
        exit 1
    fi
    rm -rf "${install_stage}"
    install_stage=""

    cd "${xui_folder}" || {
        rm -f "${xui_script_temp}"
        echo -e "${red}Failed to enter ${xui_folder}${plain}"
        exit 1
    }
    if ! is_nonempty_regular_file x-ui; then
        echo -e "${red}Installed x-ui binary is invalid${plain}"
        exit 1
    fi
    chmod +x x-ui
    if [[ -f x-ui.sh ]]; then
        chmod +x x-ui.sh
    fi

    # Check the system's architecture and rename the file accordingly.
    # The panel binary maps GOARCH=arm to "arm32" (internal/xray/process.go),
    # so the Xray binary must be named xray-linux-arm32; mtg keeps plain "arm".
    if [[ $(arch) == "armv5" || $(arch) == "armv6" || $(arch) == "armv7" ]]; then
        mv bin/xray-linux-$(arch) bin/xray-linux-arm32
        chmod +x bin/xray-linux-arm32
        if [[ -f bin/mtg-linux-$(arch) ]]; then
            mv bin/mtg-linux-$(arch) bin/mtg-linux-arm
            chmod +x bin/mtg-linux-arm
        fi
    fi
    chmod +x x-ui bin/xray-linux-$(arch)
    if [[ -f bin/mtg-linux-arm ]]; then
        chmod +x bin/mtg-linux-arm
    elif [[ -f bin/mtg-linux-$(arch) ]]; then
        chmod +x bin/mtg-linux-$(arch)
    fi

    # Restore anything from the old bin/ that the fresh release doesn't ship
    # (custom geoip/geosite files, or anything else an admin hand-placed
    # there) -- never overwrites a same-named file the new release provides,
    # so bundled assets (geoip.dat, geosite.dat, ...) still get the fresh
    # per-release copy. Runs after the arch-rename above so xray-linux-arm32/
    # mtg-linux-arm already exist under their final names there and aren't
    # mistaken for custom files needing a restore. Skips paths the panel
    # itself regenerates at runtime (config.json, mtproto/*.toml -- see
    # internal/xray/process.go, internal/mtproto/manager.go): those aren't
    # admin-placed, and restoring a stale one only resurrects dead state (an
    # orphaned mtg config for a since-deleted inbound) or the wrong
    # directory permissions.
    if [[ -n "${custom_bin_backup}" ]]; then
        local restored_custom_bin=()
        local restore_list="${custom_bin_backup}/.restore-files"
        if ! find "${custom_bin_backup}/bin" \( -type f -o -type l \) -print0 > "${restore_list}"; then
            echo -e "${red}Could not enumerate custom bin files${plain}"
            exit 1
        fi
        while IFS= read -r -d '' f; do
            local rel="${f#"${custom_bin_backup}/bin"/}"
            case "${rel}" in
                config.json | mtproto | mtproto/* | tuic | tuic/* | tuic-server | tuic-server-*) continue ;;
            esac
            if [[ ! -e "bin/${rel}" && ! -L "bin/${rel}" ]]; then
                if ! mkdir -p "bin/$(dirname "${rel}")" || ! cp -a "${f}" "bin/${rel}"; then
                    echo -e "${red}Could not restore custom bin file: ${rel}${plain}"
                    exit 1
                fi
                restored_custom_bin+=("${rel}")
            fi
        done < "${restore_list}"
        if rm -rf -- "${custom_bin_backup}"; then
            custom_bin_backup=""
            backup_moving=false
        else
            echo -e "${yellow}Custom files restored; backup remains at ${custom_bin_backup}${plain}"
        fi
        if [[ ${#restored_custom_bin[@]} -gt 0 ]]; then
            echo -e "${green}Restored custom file(s) in bin/ not shipped by this release: ${restored_custom_bin[*]}${plain}"
        fi
    fi
    rm -f bin/tuic-server bin/tuic-server-* > /dev/null 2>&1 || true
    rm -rf bin/tuic > /dev/null 2>&1 || true

    # Update x-ui cli and se set permission
    mv -f "${xui_script_temp}" /usr/bin/x-ui
    if [[ $? -ne 0 ]]; then
        rm -f "${xui_script_temp}"
        echo -e "${red}Failed to install x-ui.sh${plain}"
        exit 1
    fi
    xui_script_temp=""
    chmod +x /usr/bin/x-ui
    mkdir -p /var/log/x-ui
    ensure_postgres_for_existing_install
    config_after_install || [[ $? != 2 ]] || {
        echo -e "${red}ERROR: The panel could not be restricted to 127.0.0.1; stopping installation.${plain}" >&2
        exit 1
    }
    if ! run_xui_migrate; then
        if [[ "${xui_was_running:-false}" == "true" ]]; then
            if [[ "$release" == "alpine" ]]; then
                rc-service x-ui start > /dev/null 2>&1 || true
            else
                systemctl start x-ui > /dev/null 2>&1 || true
            fi
        fi
        echo -e "${red}ERROR: Database migration failed; stopping installation.${plain}" >&2
        exit 1
    fi
    setup_fail2ban "$fail2ban_mode"
    setup_network_rps
    ip_ssl_refresh_runner /root/cert/ip ||
        echo -e "${yellow}The IP certificate renewal job could not be refreshed. Issue the certificate again from the SSL menu.${plain}"

    # Etckeeper compatibility
    if [ -d "/etc/.git" ]; then
        if [ -f "/etc/.gitignore" ]; then
            if ! grep -q "x-ui/x-ui.db" "/etc/.gitignore"; then
                echo "" >> "/etc/.gitignore"
                echo "x-ui/x-ui.db" >> "/etc/.gitignore"
                echo -e "${green}Added x-ui.db to /etc/.gitignore for etckeeper${plain}"
            fi
        else
            echo "x-ui/x-ui.db" > "/etc/.gitignore"
            echo -e "${green}Created /etc/.gitignore and added x-ui.db for etckeeper${plain}"
        fi
    fi

    if [[ $release == "alpine" ]]; then
        xui_rc_temp="/etc/init.d/x-ui.tmp.$$"
        rm -f "${xui_rc_temp}"
        "${gh_curl_cmd[@]}" -fLRo "${xui_rc_temp}" "https://raw.githubusercontent.com/MaNixBlacks/x-ui/${script_ref}/x-ui.rc"
        if [[ $? -ne 0 ]]; then
            rm -f "${xui_rc_temp}"
            echo -e "${red}Failed to download x-ui.rc${plain}"
            exit 1
        fi
        if [[ ! -s "${xui_rc_temp}" ]]; then
            rm -f "${xui_rc_temp}"
            echo -e "${red}Downloaded x-ui.rc is empty${plain}"
            exit 1
        fi
        mv -f "${xui_rc_temp}" /etc/init.d/x-ui
        if [[ $? -ne 0 ]]; then
            rm -f "${xui_rc_temp}"
            echo -e "${red}Failed to install x-ui.rc${plain}"
            exit 1
        fi
        xui_rc_temp=""
        chmod +x /etc/init.d/x-ui
        rc-update add x-ui
        rc-service x-ui restart
    else
        # Install systemd service file
        service_installed=false

        if [ -f "x-ui.service" ]; then
            echo -e "${green}Found x-ui.service in extracted files, installing...${plain}"
            if _install_xui_service_unit "x-ui.service" "false"; then
                service_installed=true
            fi
        fi

        if [ "$service_installed" = false ]; then
            case "${release}" in
                ubuntu | debian | armbian)
                    if [ -f "x-ui.service.debian" ]; then
                        echo -e "${green}Found x-ui.service.debian in extracted files, installing...${plain}"
                        if _install_xui_service_unit "x-ui.service.debian" "false"; then
                            service_installed=true
                        fi
                    fi
                    ;;
                arch | manjaro | parch)
                    if [ -f "x-ui.service.arch" ]; then
                        echo -e "${green}Found x-ui.service.arch in extracted files, installing...${plain}"
                        if _install_xui_service_unit "x-ui.service.arch" "false"; then
                            service_installed=true
                        fi
                    fi
                    ;;
                *)
                    if [ -f "x-ui.service.rhel" ]; then
                        echo -e "${green}Found x-ui.service.rhel in extracted files, installing...${plain}"
                        if _install_xui_service_unit "x-ui.service.rhel" "false"; then
                            service_installed=true
                        fi
                    fi
                    ;;
            esac
        fi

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
            service_installed=true
        fi

        if [ "$service_installed" = true ]; then
            echo -e "${green}Setting up systemd unit...${plain}"
            chown root:root ${xui_service}/x-ui.service > /dev/null 2>&1
            chmod 644 ${xui_service}/x-ui.service > /dev/null 2>&1
            systemctl daemon-reload
            systemctl enable x-ui
            systemctl restart x-ui
        else
            echo -e "${red}Failed to install x-ui.service file${plain}"
            exit 1
        fi
    fi

    echo -e "${green}x-ui ${tag_version}${plain} installation finished, it is running now..."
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
install_base
install_x-ui $1
