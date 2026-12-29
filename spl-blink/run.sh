#!/bin/sh
# Bo cai doc lap: nhap nhay bien toc do HUD khi vm_spl.txt doi,
# va hien canh bao toc do sap toi trong 5 giay.
# Khong cai lai Android Auto hay CarPlay. Co thay vietmap-h50 de trace khong dung o 128 KB.
# Can bo VietMap BLE da co san tren xe.
# Khong va thu vien HUD. Neu xe dang dung ban va cu, tra lai ban goc.

set -u
PATH=/usr/sbin:/usr/bin:/sbin:/bin:/jci/bin
export PATH

package=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
action=menu
case "${1:-}" in
    '') ;;
    --install) action=install ;;
    --install-c) action=install-c ;;
    --install-sh) action=install-sh ;;
    --uninstall) action=uninstall ;;
    --debug) action=debug ;;
    --debug-save) action=debug-save ;;
    --check) action=check ;;
    *) printf 'Usage: sh run.sh [--install|--install-c|--install-sh|--uninstall|--debug|--debug-save|--check]\n' >&2; exit 2 ;;
esac

dest=/data_persist/vietmap-spl-blink
start=/jci/scripts/vietmap-ble-start.sh
marker='vietmap-spl-blink/spl-blink.sh'
log=
dialog_pid=

notify() {
    [ -x /jci/tools/jci-dialog ] || return 0
    if [ -n "$dialog_pid" ]; then kill "$dialog_pid" 2>/dev/null || :; fi
    XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/tmp} /jci/tools/jci-dialog --info \
        --title='SPL BLINK' --text="$1" --no-cancel </dev/null >/dev/null 2>&1 &
    dialog_pid=$!
}

fail() {
    printf 'ERROR: %s\n' "$*" >&2
    if [ -n "$log" ]; then printf 'ERROR: %s\n' "$*" >> "$log"; fi
    sync
    notify "Loi: $*"
    exit 1
}

warn() {
    printf 'WARNING: %s\n' "$*" >&2
    if [ -n "$log" ]; then printf 'WARNING: %s\n' "$*" >> "$log"; fi
    notify "Canh bao: $*"
}

if [ "$action" != check ]; then
    mount -o remount,rw "$package" 2>/dev/null || true
    mkdir -p "$package/logs" 2>/dev/null || :
    log="$package/logs/spl-blink-install.log"
    printf 'SPL BLINK | %s | %s\n' "$(date)" "$action" >> "$log" 2>/dev/null || log=
fi

if [ "$action" = menu ]; then
    [ -x /jci/tools/jci-dialog ] || fail 'Khong co hop thoai. Dung --install hoac --uninstall.'
    choice=0
    XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/tmp} /jci/tools/jci-dialog --3-button-dialog \
        --title='SPL BLINK' \
        --text='Thu log H50, hoac cai nhap nhay bien toc do.\nThu log / Cai dat / Huy' \
        --ok-label='Thu log' --cancel-label='Cai dat' --button3-label='Huy' || choice=$?
    case "$choice" in
        0) action=debug ;;
        1)
            choice=0
            XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/tmp} /jci/tools/jci-dialog --3-button-dialog \
                --title='SPL BLINK' \
                --text='Nhap nhay bien toc do khi gioi han doi.\nInstall / Uninstall / Cancel' \
                --ok-label='Install' --cancel-label='Uninstall' --button3-label='Cancel' || choice=$?
            case "$choice" in
                0) action=install ;;
                1) action=uninstall ;;
                *) printf 'Cancelled.\n'; exit 0 ;;
            esac
            if [ "$action" = install ]; then
                choice=0
                XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/tmp} /jci/tools/jci-dialog --3-button-dialog \
                    --title='SPL BLINK' \
                    --text='Chon ban cai.\nBan C / Ban bash / Huy' \
                    --ok-label='Ban C' --cancel-label='Ban bash' --button3-label='Huy' || choice=$?
                case "$choice" in
                    0) action=install-c ;;
                    1) action=install-sh ;;
                    *) printf 'Cancelled.\n'; exit 0 ;;
                esac
            fi
            ;;
        *) printf 'Cancelled.\n'; exit 0 ;;
    esac
fi

if [ "$action" = check ]; then
    [ -s "$package/spl-blink" ] || fail 'Thieu spl-blink'
    [ -s "$package/spl-blink.sh" ] || fail 'Thieu spl-blink.sh'
    [ -s "$package/h50-debug.sh" ] || fail 'Thieu h50-debug.sh'
    [ -s "$package/vietmap-h50" ] || fail 'Thieu vietmap-h50'
    [ -s "$package/libpatch-blmjcicarplay.so.orig" ] || fail 'Thieu libpatch-blmjcicarplay.so.orig'
    sh -n "$package/spl-blink.sh" || fail 'spl-blink.sh sai cu phap'
    sh -n "$package/h50-debug.sh" || fail 'h50-debug.sh sai cu phap'
    sh -n "$package/run.sh" || fail 'run.sh sai cu phap'
    printf 'Package OK. Khong ghi gi len xe.\n'
    exit 0
fi

[ "$(id -u)" = 0 ] || fail 'Can chay bang quyen root tren CMU.'
[ -s "$package/spl-blink" ] || fail 'Thieu spl-blink trong bo cai.'
[ -s "$package/spl-blink.sh" ] || fail 'Thieu spl-blink.sh trong bo cai.'
[ -s "$package/vietmap-h50" ] || fail 'Thieu vietmap-h50 trong bo cai.'
[ -s "$package/libpatch-blmjcicarplay.so.orig" ] || fail 'Thieu libpatch-blmjcicarplay.so.orig trong bo cai.'
sh -n "$package/spl-blink.sh" || fail 'spl-blink.sh sai cu phap.'

root_was_ro=no
jci_was_ro=no
watchdog=/sys/class/gpio/Watchdog\ Disable/value
watchdog_restore=

mount_opts() {
    awk -v want="$1" '$2 == want { print $4; exit }' /proc/mounts
}

pause_watchdog() {
    [ -e "$watchdog" ] || return 0
    watchdog_before=$(cat "$watchdog") || fail 'Khong doc duoc watchdog.'
    case "$watchdog_before" in
        1) ;;
        0)
            watchdog_restore=$watchdog_before
            printf '%s\n' 1 > "$watchdog" || fail 'Khong tat duoc watchdog.'
            [ "$(cat "$watchdog")" = 1 ] || fail 'Watchdog khong tat.'
            ;;
        *) fail 'Gia tri watchdog khong hop le.' ;;
    esac
}

restore_watchdog() {
    [ -n "$watchdog_restore" ] || return 0
    printf '%s\n' "$watchdog_restore" > "$watchdog" 2>/dev/null || :
    watchdog_restore=
}

restore_root() {
    if [ "$jci_was_ro" = yes ]; then
        mount -o remount,ro /jci 2>/dev/null || :
        jci_was_ro=no
    fi
    if [ "$root_was_ro" = yes ]; then
        mount -o remount,ro / 2>/dev/null || :
        root_was_ro=no
    fi
    restore_watchdog
}
trap 'restore_root' EXIT

need_rw_root() {
    pause_watchdog
    opts=$(mount_opts /)
    case ",$opts," in
        *,ro,*)
            mount -o remount,rw / || fail 'Khong ghi duoc phan vung he thong.'
            root_was_ro=yes
            ;;
    esac
    jci_opts=$(mount_opts /jci)
    case ",$jci_opts," in
        *,ro,*)
            mount -o remount,rw /jci || fail 'Khong ghi duoc /jci.'
            jci_was_ro=yes
            ;;
    esac
    scripts_opts=$(mount_opts /jci/scripts)
    case ",$scripts_opts," in
        *,ro,*)
            mount -o remount,rw /jci/scripts || fail 'Khong ghi duoc /jci/scripts.'
            ;;
    esac
}

blink_pids() {
    for pid in /proc/[0-9]*; do
        cmd=$(tr '\000' ' ' < "$pid/cmdline" 2>/dev/null) || continue
        case "$cmd" in
            *vietmap-spl-blink/spl-blink*) printf '%s\n' "${pid#/proc/}" ;;
        esac
    done
}

stop_blink() {
    pids=$(blink_pids)
    for pid in $pids; do
        kill "$pid" 2>/dev/null || :
    done
    n=0
    while [ -n "$(blink_pids)" ] && [ "$n" -lt 5 ]; do
        sleep 1
        n=$((n + 1))
    done
    for pid in $(blink_pids); do
        kill -9 "$pid" 2>/dev/null || :
    done
    rm -rf /tmp/vietmap-spl-blink.lock
}

copy_matches() {
    [ -f "$1" ] && [ -f "$2" ] || return 1
    left=$(wc -c < "$1" 2>/dev/null | tr -cd '0-9')
    right=$(wc -c < "$2" 2>/dev/null | tr -cd '0-9')
    [ -n "$left" ] && [ "$left" = "$right" ] || return 1
    if command -v cmp >/dev/null 2>&1 || which cmp >/dev/null 2>&1; then
        cmp -s "$1" "$2"
        return
    fi
    return 0
}

# Chep ra file tam roi mv. Khong ghi de file dang chay.
replace_installed() {
    src=$1
    dst=$2
    mode=$3
    stage="$dest/.install.new"
    rm -f "$stage"
    if ! cat "$src" > "$stage" 2>"$dest/write-bin.err"; then
        why=$(tr '\n' ' ' < "$dest/write-bin.err" 2>/dev/null)
        [ -n "$log" ] && printf 'replace stage failed: %s\n' "$why" >> "$log"
        rm -f "$stage"
        return 1
    fi
    if ! copy_matches "$stage" "$src"; then
        [ -n "$log" ] && printf 'replace stage mismatch\n' >> "$log"
        rm -f "$stage"
        return 1
    fi
    chmod "$mode" "$stage" 2>/dev/null || :
    if mv -f "$stage" "$dst" && copy_matches "$dst" "$src"; then
        chmod "$mode" "$dst" 2>/dev/null || :
        return 0
    fi
    rm -f "$stage"
    if cat "$src" > "$dst" 2>"$dest/write-bin.err" && copy_matches "$dst" "$src"; then
        chmod "$mode" "$dst" 2>/dev/null || :
        return 0
    fi
    why=$(tr '\n' ' ' < "$dest/write-bin.err" 2>/dev/null)
    [ -n "$log" ] && printf 'replace failed: %s\n' "$why" >> "$log"
    return 1
}

start_blink() {
    mode=
    [ -f "$dest/enable" ] || return 0
    stop_blink
    [ -f "$dest/mode" ] && mode=$(cat "$dest/mode" 2>/dev/null)
    if [ "$mode" = sh ]; then
        sh "$dest/spl-blink.sh" </dev/null >/dev/null 2>&1 &
    elif [ -x "$dest/spl-blink" ]; then
        SPL_BLINK_DEBUG=0 "$dest/spl-blink" </dev/null >/dev/null 2>&1 &
    else
        sh "$dest/spl-blink.sh" </dev/null >/dev/null 2>&1 &
    fi
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 && return 0
    which "$1" >/dev/null 2>&1 && return 0
    fail "Thieu lenh $1. Chua cai, chua sua early.sh."
}

# Kiem tra chung. Loi thi dung, chua ghi file cai dat.
check_common_ready() {
    [ -f /data_persist/vietmap-ble-radio/vietmap-h50 ] ||
        fail 'Chua thay vietmap-h50. Cai bo VietMap BLE truoc.'
    [ -f "$start" ] || [ -f /data_persist/vietmap-ble-radio/early.sh ] ||
        fail 'Khong thay vietmap-ble-start.sh hay early.sh. Chua sua file khoi dong.'
    [ -d /tmp ] && [ -w /tmp ] || fail '/tmp khong ghi duoc. Chua cai.'
    [ -d /data_persist ] && [ -w /data_persist ] || fail '/data_persist khong ghi duoc. Chua cai.'
}

check_c_ready() {
    check_common_ready
    [ -s "$package/spl-blink" ] || fail 'Thieu spl-blink. Chua cai.'
    probe=/tmp/vietmap-spl-blink.preflightbin
    cat "$package/spl-blink" > "$probe" || fail 'Khong chep duoc spl-blink de thu. Chua cai.'
    chmod 755 "$probe" 2>/dev/null || :
    got=$("$probe" --self-test 2>/dev/null) || got=
    rm -f "$probe"
    [ "$got" = 'spl-blink ok' ] || fail 'Ban C khong chay duoc tren xe nay. Chua cai, chua sua early.sh.'
    if ! sleep 0.5; then
        warn 'sleep khong nhan 0.5 giay. Van cai. Canh bao toc do co the sai nhip.'
        sleep 3
    fi
    [ -n "$log" ] && printf 'preflight c ok\n' >> "$log"
    sync
}

# Kiem tra ban bash. Loi thi dung, khong doi early.sh.
check_sh_ready() {
    check_common_ready
    [ -s "$package/spl-blink.sh" ] || fail 'Thieu spl-blink.sh. Chua cai.'
    sh -n "$package/spl-blink.sh" || fail 'spl-blink.sh sai cu phap. Chua cai.'

    for cmd in awk dd od tr wc sleep cat rm mkdir grep; do
        need_cmd "$cmd"
    done

    n=$(wc -c < "$package/spl-blink.sh" 2>/dev/null | tr -cd '0-9')
    [ -n "$n" ] && [ "$n" -gt 0 ] || fail 'wc khong do duoc kich thuoc file. Chua cai.'

    probe=/tmp/vietmap-spl-blink.preflight
    printf 'A' | dd of="$probe" bs=1 conv=notrunc 2>/dev/null || fail 'dd khong ghi duoc. Chua cai.'
    set -- $(dd if="$probe" bs=1 count=1 2>/dev/null | od -An -tu1)
    [ "${1:-}" = 65 ] || fail 'od khong doc duoc byte. Chua cai.'
    printf 'B' | dd of="$probe" bs=1 seek=0 conv=notrunc 2>/dev/null || fail 'dd khong ghi de duoc. Chua cai.'
    set -- $(dd if="$probe" bs=1 count=1 2>/dev/null | od -An -tu1)
    rm -f "$probe"
    [ "${1:-}" = 66 ] || fail 'dd seek hoac conv=notrunc khong chay. Chua cai.'

    awk 'BEGIN { exit !(1 + 1 == 2) }' || fail 'awk khong chay duoc. Chua cai.'
    probe=/tmp/vietmap-spl-blink.preflight
    awk 'BEGIN { for (i = 0; i < 64; i++) printf "%c", 0 }' > "$probe" || fail 'awk khong ghi duoc byte. Chua cai.'
    set -- $(od -An -tu1 -v "$probe" 2>/dev/null)
    rm -f "$probe"
    [ $# -eq 64 ] || fail 'od -v khong doc du het byte. Chua cai.'
    if command -v tail >/dev/null 2>&1; then
        printf 'tail-ok\n' > /tmp/vietmap-spl-blink.preflight
        got=$(tail -c +1 /tmp/vietmap-spl-blink.preflight 2>/dev/null)
        rm -f /tmp/vietmap-spl-blink.preflight
        [ "$got" = tail-ok ] || warn 'tail khong doc duoc file. App se dung dd.'
    else
        warn 'Khong co tail. App se doc trace bang dd.'
    fi
    if ! sleep 0.5; then
        warn 'sleep khong nhan 0.5 giay. Van cai. Canh bao toc do co the sai nhip.'
        sleep 3
    fi
    [ -n "$log" ] && printf 'preflight sh ok\n' >> "$log"
    sync
}

hook_start_script() {
    [ -f "$start" ] || return 1
    if grep -Fq '/data_persist/vietmap-spl-blink/mode' "$start" && grep -Fq 'vietmap-h50-route-trace.arm' "$start"; then
        return 0
    fi
    need_rw_root
    if [ ! -f "$dest/vietmap-ble-start.sh.bak" ]; then
        cp -p "$start" "$dest/vietmap-ble-start.sh.bak" || fail 'Khong sao luu duoc vietmap-ble-start.sh'
    elif ! cat "$dest/vietmap-ble-start.sh.bak" > "$start" 2>"$dest/write-start.err"; then
        # CMU nay khong ghi duoc vietmap-ble-start.sh. Lan cai truoc da chay qua early.sh.
        why="root=$(mount_opts /) err=$(tr '\n' ' ' < "$dest/write-start.err" 2>/dev/null)"
        [ -n "$log" ] && printf 'start script restore failed: %s\n' "$why" >> "$log"
        sync
        return 1
    fi
    tmp="$dest/vietmap-ble-start.sh.new"
    awk -v marker="$marker" '
        { print }
        !done && $0 ~ /^export PATH/ {
            print "if [ -f /data_persist/vietmap-spl-blink/enable ]; then"
            print "    mode="
            print "    [ -f /data_persist/vietmap-spl-blink/mode ] && mode=$(cat /data_persist/vietmap-spl-blink/mode 2>/dev/null)"
            print "    if [ \"$mode\" = sh ]; then"
            print "        sh /data_persist/vietmap-spl-blink/spl-blink.sh </dev/null >/dev/null 2>&1 &"
            print "    elif [ -x /data_persist/vietmap-spl-blink/spl-blink ]; then"
            print "        SPL_BLINK_DEBUG=0 /data_persist/vietmap-spl-blink/spl-blink </dev/null >/dev/null 2>&1 &"
            print "    fi"
            print "    : > /tmp/vietmap-h50-route-trace.arm"
            print "fi"
            done=1
        }
        END { if (!done) exit 1 }
    ' "$start" > "$tmp" || fail 'Khong chen duoc dong khoi dong vao vietmap-ble-start.sh'
    sh -n "$tmp" || fail 'vietmap-ble-start.sh sau khi sua bi sai cu phap'
    # Ghi bang redirect. cp/mv tren CMU nay da that bai du root dang rw.
    if cat "$tmp" > "$start" 2>"$dest/write-start.err"; then
        chmod 755 "$start" 2>/dev/null || :
        [ -n "$log" ] && printf 'hooked %s\n' "$start" >> "$log"
        return 0
    fi
    why="root=$(mount_opts /) err=$(tr '\n' ' ' < "$dest/write-start.err" 2>/dev/null)"
    [ -n "$log" ] && printf 'start script write failed: %s\n' "$why" >> "$log"
    sync
    return 1
}

hook_early_script() {
    early=/data_persist/vietmap-ble-radio/early.sh
    [ -f "$early" ] || return 1
    cat > "$dest/boot.sh" <<'BOOT'
#!/bin/sh
# Started from early.sh. Returns immediately.
if [ -f /data_persist/vietmap-spl-blink/enable ]; then
    mode=
    [ -f /data_persist/vietmap-spl-blink/mode ] && mode=$(cat /data_persist/vietmap-spl-blink/mode 2>/dev/null)
    if [ "$mode" = sh ]; then
        sh /data_persist/vietmap-spl-blink/spl-blink.sh </dev/null >/dev/null 2>&1 &
    elif [ -x /data_persist/vietmap-spl-blink/spl-blink ]; then
        SPL_BLINK_DEBUG=0 /data_persist/vietmap-spl-blink/spl-blink </dev/null >/dev/null 2>&1 &
    fi
    : > /tmp/vietmap-h50-route-trace.arm
fi
BOOT
    chmod 755 "$dest/boot.sh" || return 1
    if grep -Fq 'vietmap-spl-blink/boot.sh' "$early"; then
        return 0
    fi
    cp -p "$early" "$dest/early.sh.bak" || return 1
    awk '
        { print }
        !done && $0 ~ /^export PATH/ {
            print "# vietmap-spl-blink begin"
            print "if [ -f /data_persist/vietmap-spl-blink/boot.sh ]; then"
            print "    sh /data_persist/vietmap-spl-blink/boot.sh"
            print "fi"
            print "# vietmap-spl-blink end"
            done=1
        }
        END { if (!done) exit 1 }
    ' "$early" > "$dest/early.sh.new" || return 1
    sh -n "$dest/early.sh.new" || return 1
    cat "$dest/early.sh.new" > "$early" 2>"$dest/write-early.err" || return 1
    [ -n "$log" ] && printf 'hooked %s\n' "$early" >> "$log"
    return 0
}

hud_lib=/data_persist/cp-hud-mod/libpatch-blmjcicarplay.so
hud_orig_pkg="$package/libpatch-blmjcicarplay.so.orig"
hud_stage=/data_persist/cp-hud-mod/.spl-blink-hud.new
hud_orig_cksum='4200148465 34544'
hud_patched_cksum='533300802 34544'
hud_update=skipped

file_cksum() {
    set -- $(cksum < "$1" 2>/dev/null)
    [ -n "${1:-}" ] && [ -n "${2:-}" ] || return 1
    printf '%s %s\n' "$1" "$2"
}

hud_byte() {
    dd if="$1" bs=1 skip=18275 count=1 2>/dev/null | od -An -tu1 | tr -cd '0-9'
}

known_hud() {
    got=$(file_cksum "$1") || got=
    if [ -n "$got" ]; then
        [ "$got" = "$2" ]
        return
    fi
    size=$(wc -c < "$1" 2>/dev/null | tr -cd '0-9')
    [ "$size" = 34544 ] || return 1
    byte=$(hud_byte "$1")
    case "$2" in
        "$hud_orig_cksum") [ "$byte" = 10 ] ;;
        "$hud_patched_cksum") [ "$byte" = 234 ] ;;
        *) return 1 ;;
    esac
}

same_hud() {
    [ -f "$1" ] && [ -f "$2" ] || return 1
    if command -v cmp >/dev/null 2>&1 || which cmp >/dev/null 2>&1; then
        cmp -s "$1" "$2"
        return
    fi
    left=$(file_cksum "$1")
    right=$(file_cksum "$2")
    [ -n "$left" ] && [ "$left" = "$right" ]
}

log_hud() {
    [ -n "$log" ] && printf '%s\n' "$1" >> "$log"
    sync
}

restore_hud_file() {
    src=$1
    [ -f "$src" ] || return 1
    rm -f "$hud_stage"
    cat "$src" > "$hud_stage" || return 1
    chmod 0644 "$hud_stage" 2>/dev/null || :
    same_hud "$hud_stage" "$src" || return 1
    if mv -f "$hud_stage" "$hud_lib" && same_hud "$hud_lib" "$src"; then
        return 0
    fi
    rm -f "$hud_stage"
    cat "$src" > "$hud_lib" || return 1
    chmod 0644 "$hud_lib" 2>/dev/null || :
    same_hud "$hud_lib" "$src"
}

# Chi tra ban goc khi file tren xe dung la ban va cu. Khong cai ban va.
restore_stock_hud() {
    hud_update=skipped
    if [ ! -f "$hud_lib" ] || [ -L "$hud_lib" ]; then
        log_hud 'hud restore skipped: hud library missing'
        return 0
    fi
    if same_hud "$hud_lib" "$hud_orig_pkg" || known_hud "$hud_lib" "$hud_orig_cksum"; then
        hud_update=stock
        log_hud 'hud library already original'
        return 0
    fi
    if ! known_hud "$hud_lib" "$hud_patched_cksum"; then
        log_hud 'hud restore skipped: installed library is not the spl-blink patch'
        return 0
    fi
    if [ ! -f "$hud_orig_pkg" ] || ! known_hud "$hud_orig_pkg" "$hud_orig_cksum"; then
        log_hud 'hud restore skipped: original library missing'
        return 0
    fi
    if restore_hud_file "$hud_orig_pkg" && { same_hud "$hud_lib" "$hud_orig_pkg" || known_hud "$hud_lib" "$hud_orig_cksum"; }; then
        hud_update=restored
        log_hud 'hud library restored to original'
        return 0
    fi
    log_hud 'hud restore failed: previous library kept'
}

unhook_start_script() {
    if [ -f "$dest/vietmap-ble-start.sh.bak" ] && [ -f "$start" ]; then
        need_rw_root
        cat "$dest/vietmap-ble-start.sh.bak" > "$start" || fail 'Khong khoi phuc duoc vietmap-ble-start.sh'
        chmod 755 "$start" 2>/dev/null || :
    fi
    if [ -f "$dest/early.sh.bak" ] && [ -f /data_persist/vietmap-ble-radio/early.sh ]; then
        cat "$dest/early.sh.bak" > /data_persist/vietmap-ble-radio/early.sh || fail 'Khong khoi phuc duoc early.sh'
    fi
}

if [ "$action" = debug ] || [ "$action" = debug-save ]; then
    [ -s "$package/h50-debug.sh" ] || fail 'Thieu h50-debug.sh'
    summary=$(sh "$package/h50-debug.sh" summary) || fail 'Khong dem duoc log H50.'
    printf '%s\n' "$summary"
    dialog_summary=$(printf '%s' "$summary" | awk 'BEGIN { first=1 } { if (!first) printf "\\n"; printf "%s", $0; first=0 }')
    if [ "$action" = debug ] && [ -x /jci/tools/jci-dialog ]; then
        choice=0
        XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/tmp} /jci/tools/jci-dialog --question \
            --title='SPL BLINK' \
            --text="$dialog_summary\\nGhi log nay vao USB?" \
            --ok-label='Ghi USB' --cancel-label='Khong' || choice=$?
        if [ "$choice" != 0 ]; then
            notify 'Khong ghi USB. Log van nam tren xe.'
            sleep 4
            printf 'Khong ghi USB.\n'
            exit 0
        fi
    elif [ "$action" = debug ]; then
        printf 'Chua ghi USB. Dung --debug-save neu muon ghi.\n'
        exit 0
    fi
    saved=$(sh "$package/h50-debug.sh" save "$package") || fail 'Thu log that bai.'
    notify "Da luu log.\\nRut USB va mang ve may."
    sleep 4
    printf 'saved %s\n' "$saved"
    exit 0
fi

if [ "$action" = install ]; then
    fail 'Chon --install-c hoac --install-sh.'
fi

if [ "$action" = install-c ] || [ "$action" = install-sh ]; then
    if [ "$action" = install-c ]; then
        check_c_ready
    else
        check_sh_ready
    fi
    notify 'Dang cai nhap nhay bien toc do.\nDung rut USB.'
    mkdir -p "$dest" || fail 'Khong tao duoc /data_persist/vietmap-spl-blink'
    stop_blink
    [ -n "$log" ] && printf 'stopped running blink before replace\n' >> "$log"
    if [ "$action" = install-c ]; then
        if ! replace_installed "$package/spl-blink" "$dest/spl-blink" 755; then
            [ -f "$dest/enable" ] && start_blink
            fail 'Khong chep duoc spl-blink'
        fi
        rm -f "$dest/spl-blink.sh"
        printf 'c\n' > "$dest/mode" || fail 'Khong ghi duoc mode'
    else
        if ! replace_installed "$package/spl-blink.sh" "$dest/spl-blink.sh" 755; then
            [ -f "$dest/enable" ] && start_blink
            fail 'Khong chep duoc spl-blink.sh'
        fi
        rm -f "$dest/spl-blink"
        printf 'sh\n' > "$dest/mode" || fail 'Khong ghi duoc mode'
    fi
    h50=/data_persist/vietmap-ble-radio/vietmap-h50
    if [ ! -f "$dest/vietmap-h50.bak" ]; then
        cp -p "$h50" "$dest/vietmap-h50.bak" || fail 'Khong sao luu duoc vietmap-h50'
    fi
    h50_size=$(wc -c < "$h50" 2>/dev/null || echo 0)
    h50_size=$(printf '%s' "$h50_size" | tr -cd '0-9')
    pkg_size=$(wc -c < "$package/vietmap-h50" 2>/dev/null || echo 0)
    pkg_size=$(printf '%s' "$pkg_size" | tr -cd '0-9')
    if [ "$h50_size" -eq 22304 ] || [ "$h50_size" -eq "$pkg_size" ]; then
        for pid in /proc/[0-9]*; do
            cmd=$(tr '\000' ' ' < "$pid/cmdline" 2>/dev/null) || continue
            case "$cmd" in
                *vietmap-ble-radio/vietmap-h50\ *H50WireParameters.bin*) kill "${pid#/proc/}" 2>/dev/null || : ;;
            esac
        done
        sleep 1
        cat "$package/vietmap-h50" > "$h50" || fail 'Khong cap nhat duoc vietmap-h50'
        chmod 755 "$h50"
        [ -n "$log" ] && printf 'patched vietmap-h50 trace cap\n' >> "$log"
    else
        [ -n "$log" ] && printf 'skip vietmap-h50 patch, size %s\n' "$h50_size" >> "$log"
    fi
    restore_stock_hud
    sync
    : > "$dest/enable"
    rm -f "$dest/debug-enable"
    : > /tmp/vietmap-h50-route-trace.arm
    if hook_start_script; then
        hooked=start
    elif hook_early_script; then
        hooked=early
    else
        fail 'Khong gan duoc khoi dong. Xem E:\\logs\\spl-blink-install.log'
    fi
    start_blink
    sync
    if [ "$hooked" = start ]; then
        msg='Da cai. Nhap nhay dang chay.\nSau khi khoi dong lai xe, app tu chay lai.'
    else
        msg='Da cai. Nhap nhay dang chay.\nKhoi dong lai se chay qua early.sh.'
    fi
    if [ "$hud_update" = restored ]; then
        msg="$msg\nDa tra thu vien HUD ve ban goc. Khoi dong lai xe."
    elif [ "$hud_update" = stock ]; then
        msg="$msg\nThu vien HUD dang la ban goc."
    else
        msg="$msg\nChua tra duoc thu vien HUD ve ban goc."
    fi
    printf '%s\n' "$msg" >> "$log" 2>/dev/null || :
    notify "$msg"
    sleep 4
    printf '%s\n' "$msg"
    exit 0
fi

notify 'Dang go nhap nhay bien toc do.'
stop_blink
restore_stock_hud
unhook_start_script
if [ -f "$dest/vietmap-h50.bak" ] && [ -f "$package/vietmap-h50" ] &&
   cmp -s "$package/vietmap-h50" /data_persist/vietmap-ble-radio/vietmap-h50; then
    for pid in /proc/[0-9]*; do
        cmd=$(tr '\000' ' ' < "$pid/cmdline" 2>/dev/null) || continue
        case "$cmd" in
            *vietmap-ble-radio/vietmap-h50\ *H50WireParameters.bin*) kill "${pid#/proc/}" 2>/dev/null || : ;;
        esac
    done
    sleep 1
    cat "$dest/vietmap-h50.bak" > /data_persist/vietmap-ble-radio/vietmap-h50 || fail 'Khong khoi phuc duoc vietmap-h50'
    chmod 755 /data_persist/vietmap-ble-radio/vietmap-h50
fi
rm -rf "$dest"
sync
if [ "$hud_update" = restored ]; then
    notify 'Da go nhap nhay bien toc do.\nDa tra thu vien HUD ve ban goc. Khoi dong lai xe.'
else
    notify 'Da go nhap nhay bien toc do.'
fi
sleep 4
printf 'Da go.\n'
exit 0
