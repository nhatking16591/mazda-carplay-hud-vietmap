/* spl-blink: HUD speed-limit blink and advance speed warning.
 * Same behavior as spl-blink.sh, without spawning shell helpers.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <signal.h>
#include <sys/stat.h>

#ifdef _WIN32
#include <direct.h>
#include <windows.h>
#include <io.h>
#define MKDIR(path) _mkdir(path)
#define RMDIR(path) _rmdir(path)
#else
#include <unistd.h>
#include <fcntl.h>
#define MKDIR(path) mkdir(path, 0755)
#define RMDIR(path) rmdir(path)
#endif

#define STATE_SIZE 276
#define ROAD_OFF 20
#define DIST_OFF 12
#define WARN_MARK " km/h - "
#define KDC_MARK "Khu dan cu"

static char persist_path[512];
static char h50_log_path[512];
static char log_path[512];
static char lock_path[512];
static char trace_path[512];
static char state_path[512];
static char state_save_path[520];

static int debug_log = 0;
static int blinks = 3;
static int blinks_drop = 3;
static int blinks_big = 6;
static int blink_sec = 5;
static int note_up_sec = 5;
static int note_drop_sec = 7;
static int note_big_sec = 10;
static int blinks_zero = 2;
static int blinks_zero_big = 5;
static int big_drop = 10;
static int phase_sec = 1;
static int guard_left_cfg = 5;
static int poll_sec = 1;
static int warn_sec = 5;
static int warn_far_sec = 90;
static int warn_show_m = 200;
static int warn_far_m = 500;
static int kdc_sec = 60;
static int kdc_far_sec = 120;
static int kdc_far_m = 1000;
static int trace_check = 7200;
static int parse_limit_logged = 0;
static int parse_state_logged = 0;
static int parse_warn_logged = 0;
static int parse_h50_logged = 0;

static volatile int stop_flag = 0;
static int blinking = 0;
static int warn_active = 0;
static int warn_saved = 0;
static int warn_seen = 0;
static int warn_new = 0;
static int warn_shown = 0;
static int warn_live = 0;
static int warn_speed = 0;
static int warn_dist = 0;
static int warn_far = 0;
static int warn_kind = 0;
static int warn_added = 0;
static int warn_store = 0;
static int w_on[4];
static int w_kind[4];
static int w_speed[4];
static int w_dist[4];
static int w_far[4];
static int w_hold[4];
static int w_age[4];
static int w_silent[4];
static int w_gone[4];
static int w_live[4];
static int blink_on = 0;
static int blink_prev = 0;
static int blink_next = 0;
static int blink_times = 0;
static int blink_cycle = 0;
static int blink_half = 0;
static int blink_ticks = 0;
static int blink_elapsed = 0;
static long trace_pos = 0;
static int trace_count = 0;
static long h50_pos = 0;
static int h50_count = 0;
static int h50_truth_set = 0;
static int h50_truth = 0;
static int ours_set = 0;
static int ours = 0;
static int stable_set = 0;
static int stable = 0;
static int ignored_set = 0;
static int ignored = 0;
static int cleared = 0;
static int guard_left = 0;
static int settle_count = 0;
static int start_count = 0;
static int target = 0;
static int now_set = 0;
static int now_val = 0;
static int h50_set = 0;
static int h50_val = 0;

static const char *env_or(const char *name, const char *fallback)
{
    const char *v = getenv(name);
    return (v && v[0]) ? v : fallback;
}

static int env_int(const char *name, int fallback)
{
    const char *v = getenv(name);
    if (!v || !v[0])
        return fallback;
    return atoi(v);
}

static void sleep_ms(int ms)
{
#ifdef _WIN32
    Sleep((DWORD)ms);
#else
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (long)(ms % 1000) * 1000000L;
    while (!stop_flag && nanosleep(&ts, &ts) != 0)
        ;
#endif
}

static void on_signal(int sig)
{
    (void)sig;
    stop_flag = 1;
}

static void log_line(const char *fmt, ...)
{
    FILE *f;
    time_t t;
    struct tm *tm;
    va_list ap;
    char stamp[16];

    if (!debug_log)
        return;
    f = fopen(log_path, "a");
    if (!f)
        return;
    t = time(NULL);
    tm = localtime(&t);
    if (tm)
        strftime(stamp, sizeof stamp, "%H:%M:%S", tm);
    else
        strcpy(stamp, "time");
    fprintf(f, "%s ", stamp);
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static int file_exists(const char *path)
{
    struct stat st;
    return stat(path, &st) == 0;
}

static long file_size(const char *path)
{
    struct stat st;
    if (stat(path, &st) != 0)
        return -1;
    return (long)st.st_size;
}

static int read_file(const char *path, unsigned char *buf, int cap, int *out_len)
{
    FILE *f = fopen(path, "rb");
    size_t n;
    if (!f)
        return -1;
    n = fread(buf, 1, (size_t)cap, f);
    fclose(f);
    *out_len = (int)n;
    return 0;
}

static int write_file(const char *path, const void *buf, int len)
{
    FILE *f = fopen(path, "wb");
    if (!f)
        return -1;
    if (len > 0 && fwrite(buf, 1, (size_t)len, f) != (size_t)len) {
        fclose(f);
        return -1;
    }
    fclose(f);
    return 0;
}

static int write_state(const unsigned char *st)
{
    FILE *f = fopen(state_path, "r+b");
    if (!f)
        return -1;
    if (fwrite(st, 1, STATE_SIZE, f) != STATE_SIZE) {
        fclose(f);
        return -1;
    }
    fclose(f);
    return 0;
}

static int is_limit(int set, int value)
{
    return set && value >= 1 && value <= 250;
}

static void read_limit(void)
{
    FILE *f;
    char line[128];
    char digits[128];
    int i, j, bad = 0;

    now_set = 0;
    now_val = 0;
    if (!file_exists(persist_path))
        return;
    f = fopen(persist_path, "r");
    if (!f) {
        if (!parse_limit_logged) {
            log_line("parse limit failed");
            parse_limit_logged = 1;
        }
        return;
    }
    if (!fgets(line, sizeof line, f)) {
        fclose(f);
        /* empty file means cleared; represent as unset like the shell's empty string */
        parse_limit_logged = 0;
        return;
    }
    fclose(f);
    for (i = 0; line[i] && line[i] != '\n' && line[i] != '\r'; i++) {
        if (line[i] < '0' || line[i] > '9')
            bad = 1;
    }
    if (!bad) {
        if (i == 0) {
            parse_limit_logged = 0;
            return;
        }
        now_set = 1;
        now_val = atoi(line);
        parse_limit_logged = 0;
        return;
    }
    j = 0;
    for (i = 0; line[i] && line[i] != '\n' && line[i] != '\r'; i++) {
        if (line[i] >= '0' && line[i] <= '9' && j < (int)sizeof digits - 1)
            digits[j++] = line[i];
    }
    digits[j] = 0;
    if (j == 0) {
        if (!parse_limit_logged) {
            log_line("parse limit failed");
            parse_limit_logged = 1;
        }
        return;
    }
    now_set = 1;
    now_val = atoi(digits);
    if (!parse_limit_logged) {
        log_line("parse limit stripped %d", now_val);
        parse_limit_logged = 1;
    }
}

static int write_limit(int set, int value)
{
    char buf[32];
    int n;
    if (set) {
        n = sprintf(buf, "%d\n", value);
        if (write_file(persist_path, buf, n) != 0)
            return -1;
        ours_set = 1;
        ours = value;
    } else {
        if (write_file(persist_path, "", 0) != 0)
            return -1;
        ours_set = 0;
        ours = 0;
    }
    return 0;
}

static void reset_h50_scan(void)
{
    h50_pos = 0;
    h50_count = 0;
    h50_truth_set = 0;
    h50_truth = 0;
}

static void scan_h50_log(void)
{
    FILE *f;
    long size;
    char line[512];

    size = file_size(h50_log_path);
    if (size < 0) {
        reset_h50_scan();
        return;
    }
    if (size < h50_pos)
        reset_h50_scan();
    f = fopen(h50_log_path, "rb");
    if (!f) {
        reset_h50_scan();
        return;
    }
    if (fseek(f, h50_pos, SEEK_SET) != 0) {
        fclose(f);
        return;
    }
    while (fgets(line, sizeof line, f)) {
        size_t n = strlen(line);
        if (n == 0 || line[n - 1] != '\n')
            break;
        h50_pos += (long)n;
        if (strncmp(line, "SPEED_LIMIT", 11) == 0) {
            char *p = line + 11;
            int value = 0;
            int digits = 0;
            h50_count++;
            while (*p == ' ' || *p == '\t')
                p++;
            while (*p >= '0' && *p <= '9') {
                value = value * 10 + (*p - '0');
                digits++;
                p++;
            }
            if (digits > 0 && is_limit(1, value)) {
                h50_truth_set = 1;
                h50_truth = value;
                parse_h50_logged = 0;
            } else if ((digits > 0 && value == 0) ||
                       (digits == 0 && (strncmp(p, "\"\"", 2) == 0 || strncmp(p, "=\"\"", 3) == 0 ||
                                        *p == 0 || *p == '\n' || *p == '\r'))) {
                h50_truth_set = 0;
                h50_truth = 0;
                parse_h50_logged = 0;
            } else {
                h50_truth_set = 0;
                h50_truth = 0;
                if (!parse_h50_logged) {
                    log_line("parse h50 limit failed");
                    parse_h50_logged = 1;
                }
            }
        }
    }
    fclose(f);
}

static void read_truth(int *count, int *truth_set, int *truth)
{
    scan_h50_log();
    *count = h50_count;
    *truth_set = h50_truth_set;
    *truth = h50_truth;
}

static void h50_value(void)
{
    int count, truth_set, truth;
    read_limit();
    if (now_set != ours_set || (now_set && now_val != ours)) {
        h50_set = now_set;
        h50_val = now_val;
        if (now_set && now_val == 0) {
            h50_set = 0;
            h50_val = 0;
        }
        return;
    }
    read_truth(&count, &truth_set, &truth);
    if (count != start_count) {
        h50_set = truth_set;
        h50_val = truth;
    } else {
        h50_set = 1;
        h50_val = target;
    }
}

static int same_limit(int a_set, int a, int b_set, int b)
{
    if (a_set != b_set)
        return 0;
    if (!a_set)
        return 1;
    return a == b;
}

static void start_blink(int next, int previous)
{
    int count, truth_set, truth;
    target = next;
    ours_set = 1;
    ours = next;
    blinking = 1;
    blink_on = 1;
    blink_prev = previous;
    blink_next = next;
    blink_times = 0;
    blink_cycle = 0;
    blink_half = 0;
    blink_ticks = 0;
    blink_elapsed = 0;
    read_truth(&count, &truth_set, &truth);
    start_count = count;
    /* Chi doi so cu va so moi. Khong ghi 0. Nhay trong blink_sec giay. */
    log_line("blink %d (from %d, %ds, 0 zero)", next, previous, blink_sec);
    write_limit(1, previous);
}

static void step_blink(void)
{
    if (!blink_on)
        return;
    h50_value();
    if (!h50_set || h50_val != blink_next) {
        blink_on = 0;
        blinking = 0;
        log_line("stop blink %d, H50 now %d", blink_next, h50_set ? h50_val : 0);
        return;
    }
    blink_ticks++;
    blink_elapsed++;
    if (blink_elapsed >= blink_sec * 2) {
        blink_on = 0;
        blinking = 0;
        write_limit(1, blink_next);
        log_line("blink done %d", blink_next);
        return;
    }
    if (blink_ticks < phase_sec * 2)
        return;
    blink_ticks = 0;
    if (blink_half == 0) {
        blink_half = 1;
        write_limit(1, blink_next);
        return;
    }
    blink_half = 0;
    write_limit(1, blink_prev);
}

static void settle(void)
{
    int tries = 0;
    int count, truth_set, truth;
    int want_set, want;
    for (;;) {
        read_truth(&count, &truth_set, &truth);
        settle_count = count;
        read_limit();
        if (!same_limit(now_set, now_val, ours_set, ours))
            break;
        if (count != start_count) {
            want_set = truth_set;
            want = truth;
        } else {
            want_set = 1;
            want = target;
        }
        if (same_limit(want_set, want, ours_set, ours))
            break;
        if (tries >= 5)
            break;
        if (!want_set || want != target) {
            if (want_set)
                log_line("restore %d (H50 changed during blink)", want);
            else
                log_line("restore cleared (H50 changed during blink)");
        }
        if (write_limit(want_set, want) != 0) {
            log_line("restore failed");
            break;
        }
        tries++;
    }
    blinking = 0;
    guard_left = guard_left_cfg;
}

static void recheck(void)
{
    int count, truth_set, truth;
    guard_left--;
    if (!same_limit(now_set, now_val, ours_set, ours)) {
        guard_left = 0;
        return;
    }
    read_truth(&count, &truth_set, &truth);
    if (count == settle_count)
        return;
    settle_count = count;
    if (same_limit(truth_set, truth, now_set, now_val))
        return;
    if (truth_set)
        log_line("restore %d (late H50 log)", truth);
    else
        log_line("restore cleared (late H50 log)");
    if (write_limit(truth_set, truth) != 0)
        log_line("restore failed");
}

static int read_state(unsigned char *st)
{
    int len = 0;
    if (!file_exists(state_path))
        return -1;
    if (read_file(state_path, st, STATE_SIZE, &len) != 0 ||
        len != STATE_SIZE ||
        st[0] != 1 || st[1] != 0x30 || st[2] != 0x35 || st[3] != 0x48) {
        if (!parse_state_logged) {
            log_line("parse state failed");
            parse_state_logged = 1;
        }
        return -1;
    }
    parse_state_logged = 0;
    return 0;
}

static int state_dist(const unsigned char *st)
{
    return st[DIST_OFF] | (st[DIST_OFF + 1] << 8) | (st[DIST_OFF + 2] << 16) | (st[DIST_OFF + 3] << 24);
}

static void road_text(const unsigned char *st, char *out, int cap)
{
    int i, n = 0;
    int max = STATE_SIZE - ROAD_OFF;
    for (i = 0; i < max && n < cap - 1; i++) {
        unsigned char c = st[ROAD_OFF + i];
        if (c == 0)
            break;
        out[n++] = (char)c;
    }
    out[n] = 0;
}

static int road_has_mark(const unsigned char *st)
{
    char road[STATE_SIZE - ROAD_OFF + 1];
    road_text(st, road, sizeof road);
    if (strstr(road, WARN_MARK) != NULL || strstr(road, KDC_MARK) != NULL)
        return 1;
    /* "50 km/h" la thong bao doi gioi han, khong phai ten duong. */
    if (strstr(road, " km/h") != NULL && strstr(road, WARN_MARK) == NULL) {
        const char *p = road;
        if (*p < '0' || *p > '9')
            return 0;
        while (*p >= '0' && *p <= '9')
            p++;
        return strcmp(p, " km/h") == 0;
    }
    return 0;
}

static void remember_state(const unsigned char *st)
{
    if (road_has_mark(st))
        return;
    if (write_file(state_save_path, st, STATE_SIZE) == 0)
        warn_saved = 1;
}

static int paint_warn(void)
{
    unsigned char st[STATE_SIZE];
    char text[64];
    int dist, i, n;

    if (warn_kind != 2 && warn_dist < 0)
        return -1;
    if (warn_kind != 1 && !is_limit(1, warn_speed))
        return -1;
    if (read_state(st) != 0)
        return -1;
    remember_state(st);
    dist = state_dist(st);
    if (warn_kind == 1)
        n = sprintf(text, "%s - %dm", KDC_MARK, warn_dist);
    else if (warn_kind == 2)
        n = sprintf(text, "%d km/h", warn_speed);
    else
        n = sprintf(text, "%d km/h - %dm", warn_speed, warn_dist);
    if (n > STATE_SIZE - ROAD_OFF)
        n = STATE_SIZE - ROAD_OFF;
    /* Rewrite only when the visible warning changed. Each rewrite makes
     * the HUD refresh the guidance line. */
    if (strncmp((char *)st + ROAD_OFF, text, (size_t)n) == 0 &&
        st[ROAD_OFF + n] == 0 &&
        (dist <= warn_far_m || dist == warn_show_m))
        return 0;
    for (i = 0; i < STATE_SIZE - ROAD_OFF; i++)
        st[ROAD_OFF + i] = 0;
    memcpy(st + ROAD_OFF, text, (size_t)n);
    if (dist > warn_far_m) {
        st[DIST_OFF] = (unsigned char)(warn_show_m & 255);
        st[DIST_OFF + 1] = (unsigned char)((warn_show_m >> 8) & 255);
        st[DIST_OFF + 2] = (unsigned char)((warn_show_m >> 16) & 255);
        st[DIST_OFF + 3] = (unsigned char)((warn_show_m >> 24) & 255);
    }
    return write_state(st);
}

static void restore_state(void)
{
    unsigned char st[STATE_SIZE];
    unsigned char saved[STATE_SIZE];
    int len = 0;
    if (!warn_saved || !file_exists(state_save_path))
        return;
    /* Keep the live timestamp. HUD drops guidance if the stamp is old.
     * Put back the latest Vietnamese road bytes and the real turn distance. */
    if (read_state(st) == 0 && road_has_mark(st)) {
        if (read_file(state_save_path, saved, STATE_SIZE, &len) == 0 && len == STATE_SIZE) {
            memcpy(st + DIST_OFF, saved + DIST_OFF, 4);
            memcpy(st + ROAD_OFF, saved + ROAD_OFF, STATE_SIZE - ROAD_OFF);
            write_state(st);
        }
    }
    remove(state_save_path);
    warn_saved = 0;
}

static void restore_warn_limit(void)
{
    int count, truth_set, truth;
    read_truth(&count, &truth_set, &truth);
    write_limit(truth_set, truth);
    warn_active = 0;
}

static void trim_trace(void)
{
    FILE *f;
    if (!file_exists(trace_path))
        return;
    f = fopen(trace_path, "wb");
    if (!f)
        return;
    fclose(f);
    trace_pos = 0;
    log_line("trace cleared");
}

static int hex_val(char c)
{
    if (c >= '0' && c <= '9')
        return c - '0';
    if (c >= 'a' && c <= 'f')
        return c - 'a' + 10;
    if (c >= 'A' && c <= 'F')
        return c - 'A' + 10;
    return -1;
}

static int hex_byte(const char *hex, int off)
{
    int hi = hex_val(hex[off]);
    int lo = hex_val(hex[off + 1]);
    if (hi < 0 || lo < 0)
        return -1;
    return hi * 16 + lo;
}

static int parse_warn_slot(const char *hex, int off, int *dist, int *spd)
{
    int i, v;

    *dist = 0;
    for (i = off + 2; i < off + 8; i++) {
        v = hex_val(hex[i]);
        if (v < 0)
            return -1;
        *dist = *dist * 16 + v;
    }
    *spd = 0;
    for (i = off + 8; i < off + 10; i++) {
        v = hex_val(hex[i]);
        if (v < 0)
            return -1;
        *spd = *spd * 16 + v;
    }
    return 0;
}

static void note_alert(int kind, int spd, int dist);

static void apply_warn_line(const char *line)
{
    const char *hex;
    int dist, spd, n, found, off;

    if (!strstr(line, "command=0x03 "))
        return;
    hex = strstr(line, "payload_hex=");
    if (!hex) {
        if (!parse_warn_logged) {
            log_line("parse warn failed");
            parse_warn_logged = 1;
        }
        return;
    }
    hex += 12;
    n = (int)strlen(hex);
    while (n > 0 && (hex[n - 1] == '\n' || hex[n - 1] == '\r'))
        n--;
    if (n < 10) {
        if (!parse_warn_logged) {
            log_line("parse warn failed");
            parse_warn_logged = 1;
        }
        return;
    }
    found = 0;
    for (off = 0; off == 0 || (off == 10 && n >= 20); off += 10) {
        int typ = hex_byte(hex, off);
        if (typ < 0) {
            if (!parse_warn_logged) {
                log_line("parse warn failed");
                parse_warn_logged = 1;
            }
            return;
        }
        if (typ == 0xf0) {
            if (parse_warn_slot(hex, off, &dist, &spd) != 0 || !is_limit(1, spd)) {
                if (!parse_warn_logged) {
                    log_line("parse warn failed");
                    parse_warn_logged = 1;
                }
                return;
            }
            note_alert(0, spd, dist);
            found = 1;
        } else if (typ == 0x05 || typ == 0x06) {
            if (parse_warn_slot(hex, off, &dist, &spd) != 0) {
                if (!parse_warn_logged) {
                    log_line("parse warn failed");
                    parse_warn_logged = 1;
                }
                return;
            }
            note_alert(1, 0, dist);
            found = 1;
        }
        if (off == 0 && n < 20)
            break;
    }
    if (!found) {
        parse_warn_logged = 0;
        return;
    }
    warn_seen = 1;
    warn_live = 1;
    parse_warn_logged = 0;
}

static int turn_is_far(void)
{
    unsigned char st[STATE_SIZE];
    unsigned char saved[STATE_SIZE];
    int len = 0;
    if (read_state(st) != 0)
        return 0;
    /* A far warning temporarily writes 200 m. Use the saved turn distance
     * so a second warning is still judged against the real turn. */
    if (road_has_mark(st) && file_exists(state_save_path) &&
        read_file(state_save_path, saved, STATE_SIZE, &len) == 0 && len == STATE_SIZE)
        return state_dist(saved) > warn_far_m;
    return state_dist(st) > warn_far_m;
}

static void note_alert(int kind, int spd, int dist)
{
    int i, slot = -1;

    for (i = 0; i < warn_store; i++) {
        if (w_kind[i] == kind && (kind == 1 || kind == 2 || w_speed[i] == spd) &&
            (kind == 2 || dist <= w_dist[i] + 80)) {
            /* Bien da het han: khung tiep theo khong bat lai. Thong bao toc do da het thi cho lan doi sau. */
            if (!w_on[i] && kind == 2)
                continue;
            w_dist[i] = dist;
            w_speed[i] = spd;
            if (!w_on[i])
                return;
            w_live[i] = 1;
            w_silent[i] = 0;
            w_gone[i] = 0;
            if (kind == 1 && dist > kdc_far_m)
                w_hold[i] = kdc_far_sec;
            warn_kind = kind;
            warn_speed = spd;
            warn_dist = dist;
            return;
        }
    }
    for (i = 0; i < warn_store; i++) {
        if (!w_on[i]) {
            slot = i;
            break;
        }
    }
    if (slot < 0 && warn_store < 4)
        slot = warn_store++;
    if (slot < 0)
        return;
    w_on[slot] = 1;
    w_kind[slot] = kind;
    w_speed[slot] = spd;
    w_dist[slot] = dist;
    w_far[slot] = turn_is_far();
    w_hold[slot] = (kind == 1 && dist > kdc_far_m) ? kdc_far_sec : kdc_sec;
    w_age[slot] = 0;
    w_silent[slot] = 0;
    w_gone[slot] = 0;
    w_live[slot] = 1;
    warn_kind = kind;
    warn_speed = spd;
    warn_dist = dist;
    warn_added = 1;
    warn_new = 1;
    warn_shown = 0;
}

static void note_limit(int spd, int hold);

static void show_limit_only(int next, int previous, int hold, const char *why)
{
    int count, truth_set, truth;
    target = next;
    ours_set = 1;
    ours = next;
    read_truth(&count, &truth_set, &truth);
    start_count = count;
    write_limit(1, next);
    log_line("%s %d (from %d, no blink)", why, next, previous);
    note_limit(next, hold);
}

static void apply_limit_change(int next, int previous)
{
    if (next > previous) {
        show_limit_only(next, previous, note_up_sec, "limit up");
        return;
    }
    if (previous - next <= big_drop) {
        show_limit_only(next, previous, note_drop_sec, "limit down");
        return;
    }
    start_blink(next, previous);
    note_limit(next, note_big_sec);
}

static void note_limit(int spd, int hold)
{
    note_alert(2, spd, 0);
    /* note_alert dat hold theo KDC. Thong bao doi toc do giu theo thoi gian nhay bien. */
    {
        int i;
        for (i = 0; i < warn_store; i++) {
            if (w_on[i] && w_kind[i] == 2) {
                w_hold[i] = hold;
                w_speed[i] = spd;
                w_live[i] = 1;
                w_age[i] = 0;
            }
        }
    }
    log_line("limit note %d km/h", spd);
}

static void read_warn(void)
{
    FILE *f;
    long size;
    char line[512];

    warn_new = 0;
    warn_live = 0;
    w_live[0] = 0;
    w_live[1] = 0;
    w_live[2] = 0;
    w_live[3] = 0;
    size = file_size(trace_path);
    if (size < 0)
        return;
    if (size < trace_pos) {
        trace_pos = 0;
        warn_seen = 0;
        warn_shown = 0;
        warn_store = 0;
        warn_added = 0;
    }
    if (size <= trace_pos)
        return;
    f = fopen(trace_path, "rb");
    if (!f)
        return;
    if (fseek(f, trace_pos, SEEK_SET) != 0) {
        fclose(f);
        return;
    }
    while (fgets(line, sizeof line, f)) {
        size_t n = strlen(line);
        if (n == 0 || line[n - 1] != '\n')
            break;
        trace_pos += (long)n;
        apply_warn_line(line);
    }
    fclose(f);
}

static int active_warns(void)
{
    int i, n = 0;
    for (i = 0; i < warn_store; i++)
        if (w_on[i])
            n++;
    return n;
}

static void pick_warn(int tick)
{
    int i, seen = 0, want = 0;
    if (active_warns() > 1)
        want = (tick / 2) % active_warns();
    for (i = 0; i < warn_store; i++) {
        if (!w_on[i])
            continue;
        if (seen == want) {
            warn_kind = w_kind[i];
            warn_speed = w_speed[i];
            warn_dist = w_dist[i];
            warn_far = w_far[i];
            return;
        }
        seen++;
    }
}

static void expire_warns(void)
{
    int i, count, truth_set, truth;
    read_truth(&count, &truth_set, &truth);
    for (i = 0; i < warn_store; i++) {
        if (!w_on[i])
            continue;
        if (w_live[i]) {
            w_silent[i] = 0;
            w_gone[i] = 0;
        } else {
            w_silent[i]++;
        }
        if (w_kind[i] == 2) {
            w_live[i] = 1;
            if (w_age[i] >= w_hold[i] * 2) {
                w_on[i] = 0;
                log_line("limit note stop %d", w_speed[i]);
            }
            continue;
        }
        if (w_kind[i] == 1) {
            if (w_age[i] >= w_hold[i] * 2) {
                w_on[i] = 0;
                log_line("kdc stop, timeout");
                continue;
            }
            if (!w_live[i] && w_silent[i] >= 6) {
                w_on[i] = 0;
                log_line("kdc stop");
            }
            continue;
        }
        if (!w_far[i] && w_age[i] >= warn_sec * 2) {
            w_on[i] = 0;
            log_line("warn stop %d km/h", w_speed[i]);
            continue;
        }
        if (w_far[i] && truth_set && truth == w_speed[i]) {
            w_on[i] = 0;
            log_line("warn stop, limit %d", w_speed[i]);
            continue;
        }
        if (w_far[i] && !w_live[i] && w_silent[i] >= 6) {
            w_gone[i]++;
            if (w_gone[i] >= warn_far_sec * 2) {
                w_on[i] = 0;
                log_line("warn stop, timeout %d", w_speed[i]);
            }
        }
    }
}

static void show_warn(void)
{
    int tick, i;

    warn_active = 1;
    warn_saved = 0;
    warn_added = 0;
    warn_shown = 1;
    tick = 0;
    pick_warn(tick);
    paint_warn();
    if (active_warns() > 1)
        log_line("warn alt");
    else if (warn_kind == 1)
        log_line("kdc %dm", warn_dist);
    else if (warn_kind == 2)
        log_line("limit note %d km/h", warn_speed);
    else if (warn_far)
        log_line("warn %d km/h %dm, hold until limit %d or f0 ends", warn_speed, warn_dist, warn_speed);
    else
        log_line("warn %d km/h %dm", warn_speed, warn_dist);
    while (!stop_flag && (active_warns() > 0 || blink_on)) {
        read_warn();
        /* File vm_spl dang la so nhap nhay. Lay so that cua H50, khong lay file. */
        h50_value();
        if (stable_set && h50_set && is_limit(1, h50_val) && h50_val != stable) {
            int previous = stable;
            stable = h50_val;
            apply_limit_change(stable, previous);
        }
        if (warn_added) {
            warn_added = 0;
            if (active_warns() > 1)
                log_line("warn alt");
            else if (warn_kind == 1)
                log_line("kdc %dm", warn_dist);
            else if (warn_kind == 2)
                log_line("limit note %d km/h", warn_speed);
            else
                log_line("warn %d km/h %dm", warn_speed, warn_dist);
        }
        expire_warns();
        if (active_warns() == 0 && !blink_on)
            break;
        if (active_warns() > 0) {
            pick_warn(tick);
            paint_warn();
        }
        sleep_ms(500);
        if (blink_on)
            step_blink();
        else {
            int count, truth_set, truth;
            read_truth(&count, &truth_set, &truth);
            write_limit(truth_set, truth);
        }
        tick++;
        for (i = 0; i < warn_store; i++)
            if (w_on[i])
                w_age[i]++;
    }
    restore_warn_limit();
    restore_state();
    warn_shown = 1;
    log_line("warn done");
}

static void cleanup(void)
{
    if (blinking)
        settle();
    if (warn_active)
        restore_warn_limit();
    restore_state();
    RMDIR(lock_path);
}

static int self_test(void)
{
    puts("spl-blink ok");
    return 0;
}

int main(int argc, char **argv)
{
    int count, truth_set, truth;

    if (argc > 1 && strcmp(argv[1], "--self-test") == 0)
        return self_test();

    strncpy(persist_path, env_or("SPL_BLINK_PERSIST", "/data_persist/vm_spl.txt"), sizeof persist_path - 1);
    strncpy(h50_log_path, env_or("SPL_BLINK_H50_LOG", "/tmp/vietmap-h50-cmu.log"), sizeof h50_log_path - 1);
    strncpy(log_path, env_or("SPL_BLINK_LOG", "/tmp/vietmap-spl-blink.log"), sizeof log_path - 1);
    strncpy(lock_path, env_or("SPL_BLINK_LOCK", "/tmp/vietmap-spl-blink.lock"), sizeof lock_path - 1);
    strncpy(trace_path, env_or("SPL_BLINK_TRACE", "/tmp/vietmap-h50-route-trace.log"), sizeof trace_path - 1);
    strncpy(state_path, env_or("SPL_BLINK_STATE", "/tmp/vietmap-ble-radio/h50-route.state"), sizeof state_path - 1);
    blinks = env_int("SPL_BLINK_COUNT", 3);
    blinks_drop = env_int("SPL_BLINK_COUNT_DROP", 3);
    blinks_big = env_int("SPL_BLINK_COUNT_BIG_DROP", 6);
    blink_sec = env_int("SPL_BLINK_SEC", 5);
    note_up_sec = env_int("SPL_BLINK_NOTE_UP_SEC", 5);
    note_drop_sec = env_int("SPL_BLINK_NOTE_DROP_SEC", 7);
    note_big_sec = env_int("SPL_BLINK_NOTE_BIG_SEC", 10);
    blinks_zero = env_int("SPL_BLINK_COUNT_ZERO", 2);
    blinks_zero_big = env_int("SPL_BLINK_COUNT_ZERO_BIG", 5);
    big_drop = env_int("SPL_BLINK_BIG_DROP_KMH", 10);
    phase_sec = env_int("SPL_BLINK_PHASE", 1);
    guard_left_cfg = env_int("SPL_BLINK_GUARD", 5);
    poll_sec = env_int("SPL_BLINK_POLL", 1);
    warn_sec = env_int("SPL_BLINK_WARN_SEC", 5);
    warn_far_sec = env_int("SPL_BLINK_WARN_FAR_SEC", 90);
    warn_show_m = env_int("SPL_BLINK_WARN_SHOW_M", 200);
    warn_far_m = env_int("SPL_BLINK_WARN_FAR_M", 500);
    kdc_sec = env_int("SPL_BLINK_KDC_SEC", 60);
    kdc_far_sec = env_int("SPL_BLINK_KDC_FAR_SEC", 120);
    kdc_far_m = env_int("SPL_BLINK_KDC_FAR_M", 1000);
    trace_check = env_int("SPL_BLINK_TRACE_CHECK", 7200);
    debug_log = env_int("SPL_BLINK_DEBUG", 0) == 1;
    sprintf(state_save_path, "%s.warn", state_path);

    if (MKDIR(lock_path) != 0)
        return 0;

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);
#ifndef _WIN32
    signal(SIGHUP, on_signal);
#endif

    if (debug_log)
        write_file(log_path, "", 0);
    log_line("spl-blink start");

    if (file_exists(trace_path)) {
        long size = file_size(trace_path);
        if (size > 0)
            trace_pos = size;
    }

    read_limit();
    if (now_set && now_val == 0) {
        read_truth(&count, &truth_set, &truth);
        if (write_limit(truth_set, truth) == 0) {
            if (truth_set)
                log_line("recover %d (file left at 0)", truth);
            else
                log_line("recover cleared (file left at 0)");
        }
    }

    while (!stop_flag) {
        if (trace_count <= trace_check)
            trace_count++;
        else {
            trace_count = 0;
            trim_trace();
        }
        read_warn();
        if ((warn_added && active_warns() > 0) || blink_on) {
            show_warn();
            continue;
        }
        read_limit();
        if (guard_left > 0) {
            recheck();
            read_limit();
        }
        if (!now_set || now_val == 0) {
            if (stable_set && !cleared) {
                log_line("limit cleared");
                cleared = 1;
            }
            sleep_ms(poll_sec * 1000);
            continue;
        }
        if (!is_limit(now_set, now_val)) {
            if (!ignored_set || ignored != now_val) {
                log_line("ignore %d", now_val);
                ignored_set = 1;
                ignored = now_val;
            }
            sleep_ms(poll_sec * 1000);
            continue;
        }
        ignored_set = 0;
        cleared = 0;
        if (!stable_set) {
            stable_set = 1;
            stable = now_val;
            log_line("watch %d", stable);
            sleep_ms(poll_sec * 1000);
            continue;
        }
        if (now_val != stable) {
            int previous = stable;
            stable = now_val;
            apply_limit_change(stable, previous);
            show_warn();
            settle();
            continue;
        }
        sleep_ms(poll_sec * 1000);
    }

    cleanup();
    return 0;
}
