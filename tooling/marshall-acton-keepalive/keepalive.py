"""Keep Marshall ACTON III connected while the PC display is in use.

The speaker enters network standby after 10 minutes without audio and drops
Bluetooth. While the display is on, this process plays a short quiet tone so
the speaker stays awake. After the display enters save mode, the connection is
kept for one more hour, then Bluetooth is disconnected. When the display turns
back on, the speaker is reconnected automatically.
"""

from __future__ import annotations

import ctypes
import logging
import sys
import threading
import time
from ctypes import wintypes
from datetime import datetime
from pathlib import Path

import numpy as np
import sounddevice as sd
import win32api
import win32con
import win32gui

DEVICE_NAME = "ACTON III"
INTERVAL_SEC = 4 * 60
POLL_SEC = 5
SAVE_DISCONNECT_SEC = 60 * 60
TONE_HZ = 20.0
TONE_SEC = 1.0
TONE_AMPLITUDE = 0.04
SAMPLE_RATE = 44100
MUTEX_NAME = "Local\\MarshallActonIIIKeepAlive"
AUDIO_SINK = "{0000110B-0000-1000-8000-00805F9B34FB}"
SPEAKER_ADDR = 0x785EA244AAC5
GUID_CONSOLE_DISPLAY_STATE = "{6FE69556-704A-47A0-8F24-C28D936FDA47}"
PBT_POWERSETTINGCHANGE = 0x8013
SPI_GETSCREENSAVERRUNNING = 0x0072
DISPLAY_OFF = 0
DISPLAY_ON = 1
DISPLAY_DIMMED = 2

APP_DIR = Path(__file__).resolve().parent
LOG_PATH = APP_DIR / "keepalive.log"

logging.basicConfig(
    filename=str(LOG_PATH),
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
)
log = logging.getLogger("marshall-keepalive")


class SYSTEMTIME(ctypes.Structure):
    _fields_ = [
        ("wYear", wintypes.WORD),
        ("wMonth", wintypes.WORD),
        ("wDayOfWeek", wintypes.WORD),
        ("wDay", wintypes.WORD),
        ("wHour", wintypes.WORD),
        ("wMinute", wintypes.WORD),
        ("wSecond", wintypes.WORD),
        ("wMilliseconds", wintypes.WORD),
    ]


class BLUETOOTH_DEVICE_SEARCH_PARAMS(ctypes.Structure):
    _fields_ = [
        ("dwSize", wintypes.DWORD),
        ("fReturnAuthenticated", wintypes.BOOL),
        ("fReturnRemembered", wintypes.BOOL),
        ("fReturnUnknown", wintypes.BOOL),
        ("fReturnConnected", wintypes.BOOL),
        ("fIssueInquiry", wintypes.BOOL),
        ("cTimeoutMultiplier", ctypes.c_ubyte),
        ("hRadio", wintypes.HANDLE),
    ]


class BLUETOOTH_DEVICE_INFO(ctypes.Structure):
    _fields_ = [
        ("dwSize", wintypes.DWORD),
        ("Address", ctypes.c_ulonglong),
        ("ulClassofDevice", wintypes.ULONG),
        ("fConnected", wintypes.BOOL),
        ("fRemembered", wintypes.BOOL),
        ("fAuthenticated", wintypes.BOOL),
        ("stLastSeen", SYSTEMTIME),
        ("stLastUsed", SYSTEMTIME),
        ("szName", wintypes.WCHAR * 248),
    ]


class GUID_BT(ctypes.Structure):
    _fields_ = [
        ("Data1", wintypes.DWORD),
        ("Data2", wintypes.WORD),
        ("Data3", wintypes.WORD),
        ("Data4", ctypes.c_ubyte * 8),
    ]


class POWERBROADCAST_SETTING(ctypes.Structure):
    _fields_ = [
        ("PowerSetting", GUID_BT),
        ("DataLength", wintypes.DWORD),
        ("Data", wintypes.DWORD),
    ]


class DisplayMonitor:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._display_state = DISPLAY_ON
        self._ready = threading.Event()
        self._hwnd = None
        thread = threading.Thread(target=self._run, name="display-monitor", daemon=True)
        thread.start()
        self._ready.wait(timeout=5)

    def _set_display_state(self, state: int) -> None:
        with self._lock:
            previous = self._display_state
            self._display_state = state
        if previous != state:
            labels = {DISPLAY_OFF: "off", DISPLAY_ON: "on", DISPLAY_DIMMED: "dimmed"}
            log.info("Display state changed to %s", labels.get(state, state))

    def display_state(self) -> int:
        with self._lock:
            return self._display_state

    def screensaver_running(self) -> bool:
        running = wintypes.BOOL()
        ok = ctypes.windll.user32.SystemParametersInfoW(
            SPI_GETSCREENSAVERRUNNING, 0, ctypes.byref(running), 0
        )
        return bool(ok and running.value)

    def in_save_mode(self) -> bool:
        return self.display_state() == DISPLAY_OFF or self.screensaver_running()

    def _wndproc(self, hwnd, msg, wparam, lparam):
        if msg == win32con.WM_POWERBROADCAST and wparam == PBT_POWERSETTINGCHANGE:
            setting = ctypes.cast(
                lparam, ctypes.POINTER(POWERBROADCAST_SETTING)
            ).contents
            if _guid_equals(setting.PowerSetting, GUID_CONSOLE_DISPLAY_STATE):
                self._set_display_state(int(setting.Data))
            return True
        return win32gui.DefWindowProc(hwnd, msg, wparam, lparam)

    def _run(self) -> None:
        class_name = "MarshallActonDisplayMonitor"
        hinst = win32api.GetModuleHandle(None)
        wndclass = win32gui.WNDCLASS()
        wndclass.hInstance = hinst
        wndclass.lpszClassName = class_name
        wndclass.lpfnWndProc = self._wndproc
        try:
            win32gui.RegisterClass(wndclass)
        except win32gui.error:
            pass
        hwnd = win32gui.CreateWindowEx(
            0,
            class_name,
            "MarshallActonDisplayMonitor",
            0,
            0,
            0,
            0,
            0,
            0,
            0,
            hinst,
            None,
        )
        self._hwnd = hwnd
        display_guid = _guid_from_string(GUID_CONSOLE_DISPLAY_STATE)
        result = ctypes.windll.user32.RegisterPowerSettingNotification(
            wintypes.HANDLE(hwnd),
            ctypes.byref(display_guid),
            wintypes.DWORD(0),
        )
        if not result:
            log.warning("Could not register for display power notifications")
        else:
            log.info("Watching display power state")
        self._ready.set()
        win32gui.PumpMessages()


def acquire_mutex() -> int:
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    handle = kernel32.CreateMutexW(None, False, MUTEX_NAME)
    if not handle:
        raise OSError("CreateMutexW failed")
    if ctypes.get_last_error() == 183:  # ERROR_ALREADY_EXISTS
        log.info("Another keepalive instance is already running")
        sys.exit(0)
    return handle


def find_output_device() -> int | None:
    try:
        devices = sd.query_devices()
    except Exception as exc:
        log.warning("Could not query audio devices: %s", exc)
        return None

    wasapi_match = None
    any_match = None
    for index, device in enumerate(devices):
        name = str(device.get("name", ""))
        if DEVICE_NAME not in name or int(device.get("max_output_channels", 0)) <= 0:
            continue
        hostapi = sd.query_hostapis(device["hostapi"])["name"]
        if "WASAPI" in hostapi:
            wasapi_match = index
            break
        if any_match is None:
            any_match = index
    return wasapi_match if wasapi_match is not None else any_match


def play_keepalive_tone(device_index: int) -> None:
    frames = int(SAMPLE_RATE * TONE_SEC)
    t = np.arange(frames, dtype=np.float32) / SAMPLE_RATE
    fade = np.minimum(1.0, np.minimum(t / 0.05, (TONE_SEC - t) / 0.05))
    tone = (TONE_AMPLITUDE * fade * np.sin(2 * np.pi * TONE_HZ * t)).astype(np.float32)
    sd.play(tone, SAMPLE_RATE, device=device_index, blocking=True)
    log.info("Played keepalive tone on device %s", device_index)


def _guid_equals(guid: GUID_BT, value: str) -> bool:
    other = _guid_from_string(value)
    return bytes(guid) == bytes(other)


def _guid_from_string(value: str) -> GUID_BT:
    guid = GUID_BT()
    ole32 = ctypes.WinDLL("ole32")
    hr = ole32.CLSIDFromString(ctypes.c_wchar_p(value), ctypes.byref(guid))
    if hr != 0:
        raise OSError(f"CLSIDFromString failed: {hr}")
    return guid


def _find_speaker_info():
    bth = ctypes.WinDLL("bthprops.cpl")
    params = BLUETOOTH_DEVICE_SEARCH_PARAMS()
    params.dwSize = ctypes.sizeof(BLUETOOTH_DEVICE_SEARCH_PARAMS)
    params.fReturnAuthenticated = True
    params.fReturnRemembered = True
    params.fReturnUnknown = False
    params.fReturnConnected = True
    params.fIssueInquiry = False
    params.cTimeoutMultiplier = 1
    params.hRadio = None

    info = BLUETOOTH_DEVICE_INFO()
    info.dwSize = ctypes.sizeof(BLUETOOTH_DEVICE_INFO)

    find_first = bth.BluetoothFindFirstDevice
    find_first.argtypes = [
        ctypes.POINTER(BLUETOOTH_DEVICE_SEARCH_PARAMS),
        ctypes.POINTER(BLUETOOTH_DEVICE_INFO),
    ]
    find_first.restype = wintypes.HANDLE

    find_next = bth.BluetoothFindNextDevice
    find_next.argtypes = [wintypes.HANDLE, ctypes.POINTER(BLUETOOTH_DEVICE_INFO)]
    find_next.restype = wintypes.BOOL

    find_close = bth.BluetoothFindDeviceClose
    find_close.argtypes = [wintypes.HANDLE]
    find_close.restype = wintypes.BOOL

    handle = find_first(ctypes.byref(params), ctypes.byref(info))
    if not handle:
        return None

    matched = None
    try:
        while True:
            name = info.szName or ""
            if info.Address == SPEAKER_ADDR or DEVICE_NAME in name:
                matched = BLUETOOTH_DEVICE_INFO()
                ctypes.memmove(
                    ctypes.byref(matched), ctypes.byref(info), ctypes.sizeof(info)
                )
                break
            info = BLUETOOTH_DEVICE_INFO()
            info.dwSize = ctypes.sizeof(BLUETOOTH_DEVICE_INFO)
            if not find_next(handle, ctypes.byref(info)):
                break
    finally:
        find_close(handle)
    return matched


def set_speaker_connection(enable: bool) -> bool:
    """Enable or disable the A2DP Audio Sink service on ACTON III."""
    try:
        bth = ctypes.WinDLL("bthprops.cpl")
    except OSError as exc:
        log.warning("Bluetooth API unavailable: %s", exc)
        return False

    matched = _find_speaker_info()
    if matched is None:
        log.info("ACTON III was not found in the Bluetooth device list")
        return False

    set_state = bth.BluetoothSetServiceState
    set_state.argtypes = [
        wintypes.HANDLE,
        ctypes.POINTER(BLUETOOTH_DEVICE_INFO),
        ctypes.POINTER(GUID_BT),
        wintypes.DWORD,
    ]
    set_state.restype = wintypes.DWORD

    service = _guid_from_string(AUDIO_SINK)
    flags = 0x01 if enable else 0x00
    result = set_state(None, ctypes.byref(matched), ctypes.byref(service), flags)
    action = "reconnect" if enable else "disconnect"
    if result == 0:
        log.info("Requested Bluetooth %s for ACTON III", action)
        return True
    log.warning("Bluetooth %s failed with code %s", action, result)
    return False


def reconnect_speaker() -> bool:
    return set_speaker_connection(True)


def disconnect_speaker() -> bool:
    return set_speaker_connection(False)


def ensure_connected() -> int | None:
    device_index = find_output_device()
    if device_index is not None:
        return device_index
    log.info("ACTON III audio endpoint missing; attempting reconnect")
    reconnect_speaker()
    time.sleep(5)
    return find_output_device()


def maybe_play_tone(device_index: int, last_tone_at: float) -> float:
    now = time.time()
    if now - last_tone_at < INTERVAL_SEC and last_tone_at != 0:
        return last_tone_at
    try:
        play_keepalive_tone(device_index)
        return time.time()
    except Exception as exc:
        log.warning("Keepalive tone failed: %s", exc)
        return last_tone_at


def main() -> None:
    acquire_mutex()
    log.info("Marshall ACTON III keepalive started at %s", datetime.now().isoformat())
    monitor = DisplayMonitor()
    last_tone_at = 0.0
    save_started_at: float | None = None
    disconnected_for_save = False
    was_save_mode = False

    while True:
        try:
            save_mode = monitor.in_save_mode()
            now = time.time()

            if save_mode:
                if not was_save_mode:
                    save_started_at = now
                    log.info("Display entered save mode; 1 hour disconnect timer started")
                was_save_mode = True
                elapsed = now - (save_started_at or now)

                if elapsed >= SAVE_DISCONNECT_SEC:
                    if not disconnected_for_save:
                        log.info("Display has been in save mode for 1 hour; disconnecting")
                        disconnect_speaker()
                        disconnected_for_save = True
                        last_tone_at = 0.0
                else:
                    device_index = ensure_connected()
                    if device_index is not None:
                        last_tone_at = maybe_play_tone(device_index, last_tone_at)
            else:
                if was_save_mode:
                    log.info("Display woke up; reconnecting ACTON III")
                    reconnect_speaker()
                    time.sleep(3)
                    last_tone_at = 0.0
                was_save_mode = False
                save_started_at = None
                disconnected_for_save = False
                device_index = ensure_connected()
                if device_index is not None:
                    last_tone_at = maybe_play_tone(device_index, last_tone_at)
        except Exception:
            log.exception("Keepalive loop error")
        time.sleep(POLL_SEC)


if __name__ == "__main__":
    main()
