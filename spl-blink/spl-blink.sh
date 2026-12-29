#!/bin/sh
# Chay song song voi vietmap-h50.
PATH=/usr/sbin:/usr/bin:/sbin:/bin:/jci/bin
export PATH
# Gioi han that nam o vm_spl.txt, gia tri 1..250. File rong hoac 0 la xoa bien.
# vm_spl_live la moc het han HUD, khong phai toc do. Khong doc va khong ghi file do.
# Khi gioi han tang: khong nhay bien, doi dan duong 5 giay.
# Giam tu 10 km/h tro xuong: khong nhay bien, doi dan duong 7 giay.
# Giam nhieu hon 10 km/h: nhay bien 5 giay, doi dan duong 10 giay.
# Nhay bang cach doi so cu va so moi. Khong ghi 0.
# Neu dang co canh bao hoac thong tin khac, khong ghi de; them vao danh sach hien.
# Shim CarPlay doc file khoang 2 lan/giay, nen moi pha 1 giay khong bi nuot.
#
# Script va vietmap-h50 cung ghi vm_spl.txt. H50 chi ghi khi gioi han doi, nen
# neu H50 ghi dung luc script ghi de thi so moi bi mat. Log cua H50 chi them dong,
# script khong bao gio ghi vao, nen dong SPEED_LIMIT cuoi trong log la so that de
# khoi phuc. Ket thuc nhap nhay (xong hay bi ngat) luon tra file ve so moi nhat cua H50.

PERSIST=${SPL_BLINK_PERSIST:-/data_persist/vm_spl.txt}
H50_LOG=${SPL_BLINK_H50_LOG:-/tmp/vietmap-h50-cmu.log}
LOG=${SPL_BLINK_LOG:-/tmp/vietmap-spl-blink.log}
LOCK=${SPL_BLINK_LOCK:-/tmp/vietmap-spl-blink.lock}
BLINKS=${SPL_BLINK_COUNT:-3}
BLINKS_DROP=${SPL_BLINK_COUNT_DROP:-3}
BLINKS_BIG_DROP=${SPL_BLINK_COUNT_BIG_DROP:-6}
BLINKS_ZERO=${SPL_BLINK_COUNT_ZERO:-2}
BLINKS_ZERO_BIG=${SPL_BLINK_COUNT_ZERO_BIG:-5}
BIG_DROP=${SPL_BLINK_BIG_DROP_KMH:-10}
BLINK_SEC=${SPL_BLINK_SEC:-5}
NOTE_UP_SEC=${SPL_BLINK_NOTE_UP_SEC:-5}
NOTE_DROP_SEC=${SPL_BLINK_NOTE_DROP_SEC:-7}
NOTE_BIG_SEC=${SPL_BLINK_NOTE_BIG_SEC:-10}
PHASE=${SPL_BLINK_PHASE:-1}
# So chu ky POLL sau nhap nhay con doi chieu log H50.
GUARD=${SPL_BLINK_GUARD:-5}
# Chu ky kiem tra khi khong nhap nhay. Vong cho chi ton mot tien trinh sleep moi chu ky.
POLL=${SPL_BLINK_POLL:-1}
# Canh bao toc do sap toi: khung 0x03 loai 0xf0 trong trace H50.
# Chi hien khi VietMap that su gui khung do.
# Cho re <= 500 m: giu 5 giay. Cho re > 500 m: giu den khi gioi han bang so sap toi.
# Neu khung f0 het, giu them toi da 90 giay. Bien f0 moi thi hien tiep.
TRACE=${SPL_BLINK_TRACE:-/tmp/vietmap-h50-route-trace.log}
STATE=${SPL_BLINK_STATE:-/tmp/vietmap-ble-radio/h50-route.state}
WARN_SEC=${SPL_BLINK_WARN_SEC:-5}
WARN_FAR_SEC=${SPL_BLINK_WARN_FAR_SEC:-90}
WARN_SHOW_M=${SPL_BLINK_WARN_SHOW_M:-200}
WARN_FAR_M=${SPL_BLINK_WARN_FAR_M:-500}
KDC_SEC=${SPL_BLINK_KDC_SEC:-60}
KDC_FAR_SEC=${SPL_BLINK_KDC_FAR_SEC:-120}
KDC_FAR_M=${SPL_BLINK_KDC_FAR_M:-1000}
WARN_MARK=' km/h - '
KDC_MARK='Khu dan cu'
# Xoa trace sau moi 7200 vong, khoang 2 tieng. Khong do kich thuoc file.
TRACE_CHECK=${SPL_BLINK_TRACE_CHECK:-7200}
# Mac dinh khong ghi log. Dat SPL_BLINK_DEBUG=1 khi can xem.
DEBUG=${SPL_BLINK_DEBUG:-0}

warn_saved=
mkdir "$LOCK" 2>/dev/null || exit 0
# Bi dung giua luc nhap nhay (cai lai, dung dich vu) thi tra file ve so cua H50 truoc khi
# thoat, khong de bien ket o 0. Shell chay trap sau khi lenh sleep dang chay ket thuc.
blinking=
warn_active=
trap '[ -n "$blinking" ] && settle; [ -n "$warn_active" ] && restore_warn_limit; restore_state; rmdir "$LOCK" 2>/dev/null || :' EXIT
trap 'exit 0' HUP INT TERM

log() {
    [ "$DEBUG" = 1 ] || return 0
    printf '%s %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo time)" "$*" >> "$LOG"
}

nap() {
    sleep "$POLL"
}

# Dat bien now = cac chu so trong file, rong neu khong co file.
# Dung read cua shell de khong tao tien trinh; chi goi tr khi file co ky tu la.
read_limit() {
    now=
    [ -f "$PERSIST" ] || return 0
    IFS= read -r now < "$PERSIST" 2>/dev/null || :
    now=${now%"$(printf '\r')"}
    case "$now" in
        '')
            parse_limit_logged=
            ;;
        *[!0-9]*)
            now=$(printf '%s' "$now" | tr -cd '0-9')
            if [ -z "$now" ]; then
                [ -n "$parse_limit_logged" ] || log "parse limit failed"
            else
                [ -n "$parse_limit_logged" ] || log "parse limit stripped $now"
            fi
            parse_limit_logged=1
            ;;
        *)
            parse_limit_logged=
            ;;
    esac
}

# 0 la xoa bien. 1..250 la gioi han HUD chap nhan.
is_limit() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 250 ]
}

# Rong la xoa bien, giong early.sh va H50 khi mat ket noi.
write_limit() {
    if [ -n "$1" ]; then
        printf '%s\n' "$1" > "$PERSIST" 2>/dev/null || return 1
    else
        : > "$PERSIST" 2>/dev/null || return 1
    fi
    ours=$1
}

# count = so dong SPEED_LIMIT trong log H50; truth = so trong dong cuoi
# (rong khi dong cuoi la SPEED_LIMIT="" hoac chua co dong nao).
read_truth() {
    set -- $(awk '/^SPEED_LIMIT/ { n++; v = $2 } END { print n + 0, v }' "$H50_LOG" 2>/dev/null)
    count=${1:-0}
    truth=
    if is_limit "$2"; then
        truth=$2
        parse_h50_logged=
    elif [ -z "$2" ] || [ "$2" = '""' ] || [ "$2" = 0 ]; then
        parse_h50_logged=
    else
        [ -n "$parse_h50_logged" ] || log "parse h50 limit failed"
        parse_h50_logged=1
    fi
}

# Gia tri H50 muon hien luc nay, trong luc script dang nhap nhay "target".
# File khac so script vua ghi: H50 vua ghi sau script, lay file.
# File van la so cua script nhung log H50 co dong moi: so cua H50 da bi ghi de, lay log.
h50_value() {
    read_limit
    if [ "$now" != "$ours" ]; then
        h50=$now
        [ "$h50" = 0 ] && h50=
        return 0
    fi
    read_truth
    if [ "$count" != "$start_count" ]; then
        h50=$truth
    else
        h50=$target
    fi
}

# $1 = gioi han moi, $2 = gioi han truoc do.
start_blink() {
    target=$1
    previous=$2
    blink_prev=$2
    blink_next=$1
    ours=$1
    blinking=1
    blink_on=1
    blink_cycle=0
    blink_half=0
    blink_ticks=0
    blink_elapsed=0
    read_truth
    start_count=$count
    log "blink $target (from $previous, ${BLINK_SEC}s, 0 zero)"
    write_limit "$previous" || return 1
}

step_blink() {
    [ "$blink_on" = 1 ] || return 0
    h50_value
    if [ "$h50" != "$blink_next" ]; then
        blink_on=0
        blinking=
        log "stop blink $blink_next, H50 now ${h50:-cleared}"
        return 0
    fi
    blink_ticks=$((blink_ticks + 1))
    blink_elapsed=$((blink_elapsed + 1))
    if [ "$blink_elapsed" -ge $((BLINK_SEC * 2)) ]; then
        blink_on=0
        blinking=
        write_limit "$blink_next" || return 1
        log "blink done $blink_next"
        return 0
    fi
    [ "$blink_ticks" -ge $((PHASE * 2)) ] || return 0
    blink_ticks=0
    if [ "$blink_half" = 0 ]; then
        blink_half=1
        write_limit "$blink_next" || return 1
        return 0
    fi
    blink_half=0
    write_limit "$blink_prev" || return 1
}

show_limit_only() {
    target=$1
    ours=$1
    read_truth
    start_count=$count
    write_limit "$1" || return 1
    log "$3 $1 (from $2, no blink)"
    note_limit "$1" "$4"
}

apply_limit_change() {
    if [ "$1" -gt "$2" ]; then
        show_limit_only "$1" "$2" "limit up" "$NOTE_UP_SEC"
        return 0
    fi
    if [ $(($2 - $1)) -le "$BIG_DROP" ]; then
        show_limit_only "$1" "$2" "limit down" "$NOTE_DROP_SEC"
        return 0
    fi
    start_blink "$1" "$2"
    note_limit "$1" "$NOTE_BIG_SEC"
}

note_limit() {
    note_hold=$2
    note_alert 2 "$1" 0
    [ "$w1_on" = 1 ] && [ "$w1_kind" = 2 ] && w1_hold=$note_hold && w1_speed=$1 && w1_age=0
    [ "$w2_on" = 1 ] && [ "$w2_kind" = 2 ] && w2_hold=$note_hold && w2_speed=$1 && w2_age=0
    [ "$w3_on" = 1 ] && [ "$w3_kind" = 2 ] && w3_hold=$note_hold && w3_speed=$1 && w3_age=0
    [ "$w4_on" = 1 ] && [ "$w4_kind" = 2 ] && w4_hold=$note_hold && w4_speed=$1 && w4_age=0
    log "limit note $1 km/h"
}

# Sau nhap nhay: neu H50 da ghi sau script thi giu nguyen, neu khong thi ghi so moi nhat cua H50.
# Lap lai vi H50 co the ghi dung luc script ghi lan cuoi; lan kiem sau se thay dong log moi.
# Doc log truoc roi moi doc file: dong log nao den sau lan doc nay deu lam count lon hon
# settle_count, nen recheck se thay.
settle() {
    tries=0
    while :; do
        read_truth
        settle_count=$count
        read_limit
        [ "$now" = "$ours" ] || break
        if [ "$count" != "$start_count" ]; then
            want=$truth
        else
            want=$target
        fi
        [ "$want" = "$ours" ] && break
        [ "$tries" -lt 5 ] || break
        if [ "$want" != "$target" ]; then
            log "restore ${want:-cleared} (H50 changed during blink)"
        fi
        write_limit "$want" || { log "restore failed"; break; }
        tries=$((tries + 1))
    done
    blinking=
    guard=$GUARD
}

# Vai chu ky sau nhap nhay: neu log H50 co dong moi ma file van la so script ghi,
# thi so cua H50 da bi de va dong log den tre; ghi lai so trong log.
recheck() {
    guard=$((guard - 1))
    [ "$now" = "$ours" ] || { guard=0; return 0; }
    read_truth
    [ "$count" != "$settle_count" ] || return 0
    settle_count=$count
    [ "$truth" = "$now" ] && return 0
    log "restore ${truth:-cleared} (late H50 log)"
    write_limit "$truth" || log "restore failed"
}

file_size() {
    set -- $(wc -c < "$1" 2>/dev/null)
    printf '%s\n' "${1:-0}"
}

road_text() {
    dd if="$STATE" bs=1 skip=20 count=256 2>/dev/null | tr -d '\000'
}

road_marked() {
    road=$(road_text)
    case "$road" in
        *"$WARN_MARK"*|*"$KDC_MARK"*) return 0 ;;
    esac
    case "$road" in
        [0-9]*' km/h')
            num=${road% km/h}
            case "$num" in
                ''|*[!0-9]*) return 1 ;;
            esac
            return 0
            ;;
    esac
    return 1
}

# Luu nguyen 276 byte, ke ca ten duong tieng Viet. Khong doi byte qua awk.
remember_state() {
    road_marked && return 0
    set -- $(wc -c < "$STATE" 2>/dev/null)
    [ "${1:-0}" -eq 276 ] || return 1
    dd if="$STATE" of="$STATE.warn" bs=276 count=1 2>/dev/null || return 1
    set -- $(wc -c < "$STATE.warn" 2>/dev/null)
    [ "${1:-0}" -eq 276 ] || return 1
    warn_saved="$STATE.warn"
    return 0
}

# Doc ca file 276 byte mot lan, sua trong awk, roi ghi lai.
# od khong co -v se gom cac dong trung, nen phai dung -v.
# Giu nguyen header va moc thoi gian H50 vua ghi. HUD bo file neu moc qua 5 giay
# hoac kich thuoc khac 276 byte.
# Cho re > 500 m: doi khoang cach thanh 200 m de dong ten duong hien ra.
# Cho re <= 500 m: giu khoang cach that, chi doi dong ten duong.
paint_warn() {
    state_dist=
    [ -n "$warn_dist" ] || return 1
    if [ "$warn_kind" != 1 ]; then
        [ -n "$warn_speed" ] || return 1
    fi
    if [ "$warn_kind" != 2 ]; then
        [ -n "$warn_dist" ] || return 1
    fi
    [ -f "$STATE" ] || return 1
    set -- $(wc -c < "$STATE" 2>/dev/null)
    if [ "${1:-0}" -ne 276 ]; then
        [ -n "$parse_state_logged" ] || log "parse state failed"
        parse_state_logged=1
        return 1
    fi
    remember_state || return 1
    if [ "$warn_kind" = 1 ]; then
        text="${KDC_MARK} - ${warn_dist}m"
    elif [ "$warn_kind" = 2 ]; then
        text="${warn_speed} km/h"
    else
        text="${warn_speed} km/h - ${warn_dist}m"
    fi
    road=$(road_text)
    set -- $(od -An -tu1 -j 12 -N 4 "$STATE" 2>/dev/null)
    if [ $# -eq 4 ]; then
        state_dist=$(( $1 + $2 * 256 + $3 * 65536 + $4 * 16777216 ))
        if [ "$road" = "$text" ] && { [ "$state_dist" -le "$WARN_FAR_M" ] || [ "$state_dist" -eq "$WARN_SHOW_M" ]; }; then
            return 0
        fi
    fi
    overlay="$STATE.overlay"
    info=$(od -An -tu1 -v "$STATE" 2>/dev/null | awk -v text="$text" -v show="$WARN_SHOW_M" -v farm="$WARN_FAR_M" -v overlay="$overlay" '
        BEGIN {
            for (i = 1; i < 256; i++) ord[sprintf("%c", i)] = i
        }
        {
            for (i = 1; i <= NF; i++) b[++n] = $i + 0
        }
        END {
            if (n != 276) exit 1
            if (b[1] != 1 || b[2] != 48 || b[3] != 53 || b[4] != 72) exit 1
            dist = b[13] + b[14] * 256 + b[15] * 65536 + b[16] * 16777216
            for (i = 21; i <= 276; i++) b[i] = 0
            for (i = 1; i <= length(text) && i <= 256; i++) {
                ch = substr(text, i, 1)
                b[20 + i] = ord[ch] + 0
            }
            if (dist > farm) {
                b[13] = show % 256
                b[14] = int(show / 256) % 256
                b[15] = int(show / 65536) % 256
                b[16] = int(show / 16777216) % 256
            }
            for (i = 1; i <= 276; i++) printf "%c", b[i] > overlay
            close(overlay)
            print dist
        }
    ') || {
        [ -n "$parse_state_logged" ] || log "parse state failed"
        parse_state_logged=1
        return 1
    }
    parse_state_logged=
    set -- $info
    state_dist=${1:-}
    set -- $(wc -c < "$overlay" 2>/dev/null)
    [ "${1:-0}" -eq 276 ] || return 1
    dd if="$overlay" of="$STATE" bs=276 count=1 conv=notrunc 2>/dev/null || return 1
    rm -f "$overlay"
    return 0
}

restore_state() {
    [ -n "$warn_saved" ] && [ -f "$warn_saved" ] || return 0
    # Chi tra ten duong neu file van dang la chu canh bao.
    # Giu moc thoi gian H50 vua ghi. HUD bo file neu moc qua 5 giay.
    # Ten duong tieng Viet duoc chep nguyen byte, khong cat giua ky tu.
    if road_marked; then
        set -- $(wc -c < "$STATE" 2>/dev/null)
        saved_n=$(wc -c < "$warn_saved" 2>/dev/null)
        saved_n=$(printf '%s' "$saved_n" | tr -cd '0-9')
        if [ "${1:-0}" -eq 276 ] && [ "${saved_n:-0}" -eq 276 ]; then
            dd if="$warn_saved" of="$STATE" bs=1 skip=12 seek=12 count=4 conv=notrunc 2>/dev/null || :
            dd if="$warn_saved" of="$STATE" bs=1 skip=20 seek=20 count=256 conv=notrunc 2>/dev/null || :
        fi
    fi
    rm -f "$warn_saved"
    warn_saved=
}

restore_warn_limit() {
    read_truth
    write_limit "$truth" || :
    warn_active=
}

# Xoa noi dung trace cu. Giu nguyen ten file de H50 ghi tiep.
trim_trace() {
    [ -f "$TRACE" ] || return 0
    : > "$TRACE" 2>/dev/null || return 0
    trace_pos=0
    log "trace cleared"
}

# Chi lay phan trace moi. Khong doc lai ca file moi giay.
copy_trace_tail() {
    chunk_file="$LOG.chunk"
    if [ "$have_tail" = 1 ]; then
        if [ "$trace_pos" -eq 0 ]; then
            cat "$TRACE" > "$chunk_file" 2>/dev/null || return 1
        else
            tail -c +"$((trace_pos + 1))" "$TRACE" > "$chunk_file" 2>/dev/null || return 1
        fi
        return 0
    fi
    if [ "$trace_pos" -eq 0 ]; then
        cat "$TRACE" > "$chunk_file" 2>/dev/null || return 1
        return 0
    fi
    blocks=$((trace_pos / 4096))
    rest=$((trace_pos % 4096))
    dd if="$TRACE" bs=4096 skip="$blocks" of="$LOG.skip" 2>/dev/null || return 1
    if [ "$rest" -eq 0 ]; then
        cat "$LOG.skip" > "$chunk_file" 2>/dev/null || return 1
        rm -f "$LOG.skip"
    else
        dd if="$LOG.skip" bs=1 skip="$rest" of="$chunk_file" 2>/dev/null || return 1
        rm -f "$LOG.skip"
    fi
}

read_new_chunk() {
    chunk_file="$LOG.chunk"
    copy_trace_tail || return 1
    if [ ! -s "$chunk_file" ]; then
        # Khong co byte moi. Chi luc nay moi do lai kich thuoc, de biet trace vua bi xoa.
        if [ "$trace_pos" -gt 0 ]; then
            size=$(file_size "$TRACE")
            if [ "$size" -lt "$trace_pos" ]; then
                trace_pos=0
                warn_seen=0
                warn_shown=0
                warn_added=0
                w1_on=0
                w2_on=0
                w3_on=0
                w4_on=0
                w1_kind=
                w2_kind=
                w3_kind=
                w4_kind=
                w1_speed=
                w2_speed=
                w3_speed=
                w4_speed=
                read_new_chunk
                return $?
            fi
        fi
        return 1
    fi
    set -- $(wc -c < "$chunk_file" 2>/dev/null)
    chunk_size=${1:-0}
    [ "$chunk_size" -gt 0 ] || return 1
    trace_pos=$((trace_pos + chunk_size))
    return 0
}

# Doc phan trace moi. warn_new=1 o khung 0xf0 dau tien cua mot lan bao.
# Khong xoa warn_speed khi chua co dong moi, de vong 5 giay van con chu de ghi.
turn_is_far() {
    state_dist=
    src=$STATE
    paint_probe=0
    [ -f "$STATE" ] || return 1
    set -- $(wc -c < "$STATE" 2>/dev/null)
    [ "${1:-0}" -eq 276 ] || return 1
    # Canh bao xa tam ghi 200 m. Doc khoang cach that trong ban luu.
    if road_marked && [ -f "$STATE.warn" ]; then
        src="$STATE.warn"
    fi
    set -- $(od -An -tu1 -j 12 -N 4 "$src" 2>/dev/null)
    [ $# -eq 4 ] || return 1
    state_dist=$(( $1 + $2 * 256 + $3 * 65536 + $4 * 16777216 ))
    [ "$state_dist" -gt "$WARN_FAR_M" ]
}

note_alert() {
    kind=$1
    spd=$2
    dist=$3
    slot=
    hold=$KDC_SEC
    [ "$kind" = 1 ] && [ "$dist" -gt "$KDC_FAR_M" ] && hold=$KDC_FAR_SEC
    if [ -n "$w1_kind" ] && [ "$w1_kind" = "$kind" ] && { [ "$kind" = 1 ] || [ "$kind" = 2 ] || [ "$spd" = "$w1_speed" ]; } && { [ "$kind" = 2 ] || { [ -n "$w1_dist" ] && [ "$dist" -le $((w1_dist + 80)) ]; }; }; then
        if [ "$w1_on" = 1 ] || [ "$kind" != 2 ]; then
            w1_dist=$dist
            w1_speed=$spd
            if [ "$w1_on" = 1 ]; then
                w1_live=1
                w1_silent=0
                w1_gone=0
                [ "$kind" = 1 ] && [ "$dist" -gt "$KDC_FAR_M" ] && w1_hold=$KDC_FAR_SEC
                warn_kind=$kind
                warn_speed=$spd
                warn_dist=$dist
            fi
            return 0
        fi
    fi
    if [ -n "$w2_kind" ] && [ "$w2_kind" = "$kind" ] && { [ "$kind" = 1 ] || [ "$kind" = 2 ] || [ "$spd" = "$w2_speed" ]; } && { [ "$kind" = 2 ] || { [ -n "$w2_dist" ] && [ "$dist" -le $((w2_dist + 80)) ]; }; }; then
        if [ "$w2_on" = 1 ] || [ "$kind" != 2 ]; then
            w2_dist=$dist
            w2_speed=$spd
            if [ "$w2_on" = 1 ]; then
                w2_live=1
                w2_silent=0
                w2_gone=0
                [ "$kind" = 1 ] && [ "$dist" -gt "$KDC_FAR_M" ] && w2_hold=$KDC_FAR_SEC
                warn_kind=$kind
                warn_speed=$spd
                warn_dist=$dist
            fi
            return 0
        fi
    fi
    if [ -n "$w3_kind" ] && [ "$w3_kind" = "$kind" ] && { [ "$kind" = 1 ] || [ "$kind" = 2 ] || [ "$spd" = "$w3_speed" ]; } && { [ "$kind" = 2 ] || { [ -n "$w3_dist" ] && [ "$dist" -le $((w3_dist + 80)) ]; }; }; then
        if [ "$w3_on" = 1 ] || [ "$kind" != 2 ]; then
            w3_dist=$dist
            w3_speed=$spd
            if [ "$w3_on" = 1 ]; then
                w3_live=1
                w3_silent=0
                w3_gone=0
                [ "$kind" = 1 ] && [ "$dist" -gt "$KDC_FAR_M" ] && w3_hold=$KDC_FAR_SEC
                warn_kind=$kind
                warn_speed=$spd
                warn_dist=$dist
            fi
            return 0
        fi
    fi
    if [ -n "$w4_kind" ] && [ "$w4_kind" = "$kind" ] && { [ "$kind" = 1 ] || [ "$kind" = 2 ] || [ "$spd" = "$w4_speed" ]; } && { [ "$kind" = 2 ] || { [ -n "$w4_dist" ] && [ "$dist" -le $((w4_dist + 80)) ]; }; }; then
        if [ "$w4_on" = 1 ] || [ "$kind" != 2 ]; then
            w4_dist=$dist
            w4_speed=$spd
            if [ "$w4_on" = 1 ]; then
                w4_live=1
                w4_silent=0
                w4_gone=0
                [ "$kind" = 1 ] && [ "$dist" -gt "$KDC_FAR_M" ] && w4_hold=$KDC_FAR_SEC
                warn_kind=$kind
                warn_speed=$spd
                warn_dist=$dist
            fi
            return 0
        fi
    fi
    if [ "$w1_on" != 1 ]; then
        slot=1
    elif [ "$w2_on" != 1 ]; then
        slot=2
    elif [ "$w3_on" != 1 ]; then
        slot=3
    elif [ "$w4_on" != 1 ]; then
        slot=4
    else
        return 0
    fi
    if turn_is_far; then far=1; else far=0; fi
    if [ "$slot" = 1 ]; then
        w1_on=1; w1_kind=$kind; w1_speed=$spd; w1_dist=$dist; w1_far=$far; w1_hold=$hold; w1_age=0; w1_silent=0; w1_gone=0; w1_live=1
    elif [ "$slot" = 2 ]; then
        w2_on=1; w2_kind=$kind; w2_speed=$spd; w2_dist=$dist; w2_far=$far; w2_hold=$hold; w2_age=0; w2_silent=0; w2_gone=0; w2_live=1
    elif [ "$slot" = 3 ]; then
        w3_on=1; w3_kind=$kind; w3_speed=$spd; w3_dist=$dist; w3_far=$far; w3_hold=$hold; w3_age=0; w3_silent=0; w3_gone=0; w3_live=1
    else
        w4_on=1; w4_kind=$kind; w4_speed=$spd; w4_dist=$dist; w4_far=$far; w4_hold=$hold; w4_age=0; w4_silent=0; w4_gone=0; w4_live=1
    fi
    warn_kind=$kind
    warn_speed=$spd
    warn_dist=$dist
    warn_added=1
    warn_new=1
    warn_shown=0
}

active_warns() {
    n=0
    [ "$w1_on" = 1 ] && n=$((n + 1))
    [ "$w2_on" = 1 ] && n=$((n + 1))
    [ "$w3_on" = 1 ] && n=$((n + 1))
    [ "$w4_on" = 1 ] && n=$((n + 1))
    warn_active_n=$n
}

pick_warn() {
    active_warns
    want=0
    [ "$warn_active_n" -gt 1 ] && want=$(( (warn_tick / 2) % warn_active_n ))
    seen=0
    if [ "$w1_on" = 1 ]; then
        if [ "$seen" = "$want" ]; then
            warn_kind=$w1_kind
            warn_speed=$w1_speed
            warn_dist=$w1_dist
            warn_far=$w1_far
            return 0
        fi
        seen=$((seen + 1))
    fi
    if [ "$w2_on" = 1 ]; then
        if [ "$seen" = "$want" ]; then
            warn_kind=$w2_kind
            warn_speed=$w2_speed
            warn_dist=$w2_dist
            warn_far=$w2_far
            return 0
        fi
        seen=$((seen + 1))
    fi
    if [ "$w3_on" = 1 ]; then
        if [ "$seen" = "$want" ]; then
            warn_kind=$w3_kind
            warn_speed=$w3_speed
            warn_dist=$w3_dist
            warn_far=$w3_far
            return 0
        fi
        seen=$((seen + 1))
    fi
    if [ "$w4_on" = 1 ]; then
        warn_kind=$w4_kind
        warn_speed=$w4_speed
        warn_dist=$w4_dist
        warn_far=$w4_far
    fi
}

expire_one() {
    on=$1
    live=$2
    far=$3
    age=$4
    silent=$5
    gone=$6
    speed=$7
    kind=$8
    hold=$9
    if [ "$on" != 1 ]; then
        expire_on=0
        expire_silent=$silent
        expire_gone=$gone
        return 0
    fi
    if [ "$live" = 1 ]; then
        silent=0
        gone=0
    else
        silent=$((silent + 1))
    fi
    stop=0
    if [ "$kind" = 2 ]; then
        if [ "$age" -ge $((hold * 2)) ]; then
            stop=1
            log "limit note stop $speed"
        fi
    elif [ "$kind" = 1 ]; then
        if [ "$age" -ge $((hold * 2)) ]; then
            stop=1
            log "kdc stop, timeout"
        elif [ "$live" = 0 ] && [ "$silent" -ge 6 ]; then
            stop=1
            log "kdc stop"
        fi
    elif [ "$far" = 0 ] && [ "$age" -ge "$warn_ticks" ]; then
        stop=1
        log "warn stop $speed km/h"
    elif [ "$far" = 1 ] && [ "$truth" = "$speed" ]; then
        stop=1
        log "warn stop, limit $speed"
    elif [ "$far" = 1 ] && [ "$live" = 0 ] && [ "$silent" -ge 6 ]; then
        gone=$((gone + 1))
        if [ "$gone" -ge "$warn_far_ticks" ]; then
            stop=1
            log "warn stop, timeout $speed"
        fi
    fi
    expire_on=$on
    expire_silent=$silent
    expire_gone=$gone
    [ "$stop" = 1 ] && expire_on=0
}

expire_warns() {
    read_truth
    expire_one "$w1_on" "$w1_live" "$w1_far" "$w1_age" "$w1_silent" "$w1_gone" "$w1_speed" "$w1_kind" "$w1_hold"
    w1_on=$expire_on
    w1_silent=$expire_silent
    w1_gone=$expire_gone
    expire_one "$w2_on" "$w2_live" "$w2_far" "$w2_age" "$w2_silent" "$w2_gone" "$w2_speed" "$w2_kind" "$w2_hold"
    w2_on=$expire_on
    w2_silent=$expire_silent
    w2_gone=$expire_gone
    expire_one "$w3_on" "$w3_live" "$w3_far" "$w3_age" "$w3_silent" "$w3_gone" "$w3_speed" "$w3_kind" "$w3_hold"
    w3_on=$expire_on
    w3_silent=$expire_silent
    w3_gone=$expire_gone
    expire_one "$w4_on" "$w4_live" "$w4_far" "$w4_age" "$w4_silent" "$w4_gone" "$w4_speed" "$w4_kind" "$w4_hold"
    w4_on=$expire_on
    w4_silent=$expire_silent
    w4_gone=$expire_gone
}

read_warn() {
    warn_new=0
    warn_live=0
    w1_live=0
    w2_live=0
    w3_live=0
    w4_live=0
    [ -f "$TRACE" ] || return 0
    read_new_chunk || return 0
    grep -q 'command=0x03 ' "$LOG.chunk" || return 0
    parsed=$(awk '
        /command=0x03 / {
            at = index($0, "payload_hex=")
            if (at == 0) next
            hex = tolower(substr($0, at + 12))
            sub(/\r$/, "", hex)
            if (length(hex) < 10) {
                print "FAIL"
                next
            }
            found = 0
            for (slot = 0; slot < 2; slot++) {
                off = slot * 10 + 1
                if (slot == 1 && length(hex) < 20) continue
                typ = substr(hex, off, 2)
                dist = 0
                bad = 0
                for (i = off + 2; i <= off + 7; i++) {
                    c = index("0123456789abcdef", substr(hex, i, 1)) - 1
                    if (c < 0) bad = 1
                    dist = dist * 16 + c
                }
                spd = 0
                for (i = off + 8; i <= off + 9; i++) {
                    c = index("0123456789abcdef", substr(hex, i, 1)) - 1
                    if (c < 0) bad = 1
                    spd = spd * 16 + c
                }
                if (typ == "f0") {
                    if (bad || spd < 1 || spd > 250) print "FAIL"
                    else print "WARN " spd " " dist
                    found = 1
                } else if (typ == "05" || typ == "06") {
                    if (bad) print "FAIL"
                    else print "KDC " dist
                    found = 1
                }
            }
            if (found == 0) print "CLEAR"
        }
    ' "$LOG.chunk")
    [ -n "$parsed" ] || return 0
    printf '%s\n' "$parsed" > "$LOG.warn"
    while IFS= read -r line; do
        case "$line" in
            WARN\ *)
                set -- $line
                note_alert 0 "$2" "$3"
                warn_seen=1
                warn_live=1
                parse_warn_logged=
                ;;
            KDC\ *)
                set -- $line
                note_alert 1 0 "$2"
                warn_seen=1
                warn_live=1
                parse_warn_logged=
                ;;
            CLEAR)
                parse_warn_logged=
                ;;
            FAIL)
                [ -n "$parse_warn_logged" ] || log "parse warn failed"
                parse_warn_logged=1
                ;;
        esac
    done < "$LOG.warn"
    rm -f "$LOG.warn"
}

begin_warn() {
    warn_far=0
    paint_warn || :
    [ -n "$state_dist" ] && [ "$state_dist" -gt "$WARN_FAR_M" ] && warn_far=1
    warn_shown=1
    if [ "$warn_far" = 1 ]; then
        log "warn ${warn_speed} km/h ${warn_dist}m, hold until limit ${warn_speed} or f0 ends"
    else
        log "warn ${warn_speed} km/h ${warn_dist}m"
    fi
}

reached_warn_speed() {
    read_truth
    [ "$truth" = "$warn_speed" ]
}

show_warn() {
    warn_active=1
    warn_saved=
    warn_added=0
    warn_shown=1
    warn_tick=0
    warn_ticks=$((WARN_SEC * 2))
    warn_far_ticks=$((WARN_FAR_SEC * 2))
    pick_warn
    paint_warn || :
    active_warns
    if [ "$warn_active_n" -gt 1 ]; then
        log "warn alt"
    elif [ "$warn_kind" = 1 ]; then
        log "kdc ${warn_dist}m"
    elif [ "$warn_kind" = 2 ]; then
        log "limit note ${warn_speed} km/h"
    elif [ "$warn_far" = 1 ]; then
        log "warn ${warn_speed} km/h ${warn_dist}m, hold until limit ${warn_speed} or f0 ends"
    else
        log "warn ${warn_speed} km/h ${warn_dist}m"
    fi
    while :; do
        active_warns
        [ "$warn_active_n" -gt 0 ] || [ "$blink_on" = 1 ] || break
        read_warn
        # File vm_spl dang la so nhap nhay. Lay so that cua H50, khong lay file.
        h50_value
        if [ -n "$stable" ] && is_limit "$h50" && [ "$h50" != "$stable" ]; then
            previous=$stable
            stable=$h50
            apply_limit_change "$stable" "$previous"
        fi
        if [ "$warn_added" = 1 ]; then
            warn_added=0
            active_warns
            if [ "$warn_active_n" -gt 1 ]; then
                log "warn alt"
            elif [ "$warn_kind" = 1 ]; then
                log "kdc ${warn_dist}m"
            elif [ "$warn_kind" = 2 ]; then
                log "limit note ${warn_speed} km/h"
            else
                log "warn ${warn_speed} km/h ${warn_dist}m"
            fi
        fi
        expire_warns
        active_warns
        [ "$warn_active_n" -gt 0 ] || [ "$blink_on" = 1 ] || break
        if [ "$warn_active_n" -gt 0 ]; then
            pick_warn
            paint_warn || :
        fi
        sleep 0.5
        if [ "$blink_on" = 1 ]; then
            step_blink
        else
            read_truth
            write_limit "$truth" || :
        fi
        warn_tick=$((warn_tick + 1))
        [ "$w1_on" = 1 ] && w1_age=$((w1_age + 1))
        [ "$w2_on" = 1 ] && w2_age=$((w2_age + 1))
        [ "$w3_on" = 1 ] && w3_age=$((w3_age + 1))
        [ "$w4_on" = 1 ] && w4_age=$((w4_age + 1))
    done
    restore_warn_limit
    restore_state
    warn_shown=1
    log "warn done"
}

[ "$DEBUG" = 1 ] && : > "$LOG"
log "spl-blink start"
stable=
ignored=
cleared=
ours=
guard=0
settle_count=0
trace_pos=0
trace_count=0
warn_seen=0
warn_shown=0
warn_live=0
warn_added=0
warn_saved=
warn_kind=0
warn_speed=
warn_dist=0
w1_on=0
w2_on=0
w3_on=0
w4_on=0
w1_kind=
w2_kind=
w3_kind=
w4_kind=
w1_dist=
w2_dist=
w3_dist=
w4_dist=
w1_speed=
w2_speed=
w3_speed=
w4_speed=
w1_hold=60
w2_hold=60
w3_hold=60
w4_hold=60
blink_on=0
parse_limit_logged=
parse_state_logged=
parse_warn_logged=
parse_h50_logged=
have_tail=0
command -v tail >/dev/null 2>&1 && have_tail=1
# Bo qua khung cu trong trace. Chi bao khi VietMap gui khung moi.
if [ -f "$TRACE" ]; then
    trace_pos=$(file_size "$TRACE")
fi

# Chi script nay ghi 0 (H50 va early.sh xoa bang file rong). File con 0 luc khoi dong nghia la
# lan truoc bi dung han giua pha tat (kill -9): lay lai so trong log H50.
read_limit
if [ "$now" = "0" ]; then
    read_truth
    write_limit "$truth" && log "recover ${truth:-cleared} (file left at 0)"
fi

while :; do
    # count <= 7200: tang count. Du 2 tieng thi xoa trace cu.
    if [ "$trace_count" -le "$TRACE_CHECK" ]; then
        trace_count=$((trace_count + 1))
    else
        trace_count=0
        trim_trace
    fi
    read_warn
    if [ "$warn_added" = 1 ] || [ "$blink_on" = 1 ]; then
        active_warns
        if [ "$warn_active_n" -gt 0 ] || [ "$blink_on" = 1 ]; then
            show_warn
            continue
        fi
    fi
    read_limit
    if [ "$guard" -gt 0 ]; then
        recheck
        read_limit
    fi
    if [ -z "$now" ] || [ "$now" = "0" ]; then
        if [ -n "$stable" ] && [ -z "$cleared" ]; then
            log "limit cleared"
            cleared=1
        fi
        nap
        continue
    fi
    if ! is_limit "$now"; then
        if [ "$now" != "$ignored" ]; then
            log "ignore $now"
            ignored=$now
        fi
        nap
        continue
    fi
    ignored=
    cleared=
    if [ -z "$stable" ]; then
        stable=$now
        log "watch $stable"
        nap
        continue
    fi
    if [ "$now" != "$stable" ]; then
        previous=$stable
        stable=$now
        apply_limit_change "$stable" "$previous"
        show_warn
        settle
        continue
    fi
    nap
done
