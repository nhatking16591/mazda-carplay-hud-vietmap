#!/usr/bin/env python3
"""Mo phong man HUD theo logic spl-blink hien tai.

Chay giao dien:
    python hud_sim.py

Chay kiem tra khong can cua so:
    python hud_sim.py --self-test
"""
from __future__ import annotations

import argparse
import sys
from dataclasses import dataclass, field


WARN_MARK = " km/h - "
KDC_MARK = "Khu dan cu"
GUIDE_SHOW_M = 500


@dataclass
class WarnItem:
    on: bool = False
    kind: int = 0
    speed: int = 0
    dist: int = 0
    far: bool = False
    hold: int = 60
    age: int = 0
    silent: int = 0
    gone: int = 0
    live: bool = False


@dataclass
class HudFrame:
    time_s: float
    limit_file: int
    sign: str
    guide_visible: bool
    distance_m: int
    road: str
    note: str


@dataclass
class HudSim:
    patched_lib: bool = False
    blinks: int = 3
    blinks_big: int = 5
    blinks_zero: int = 2
    blinks_zero_big: int = 5
    big_drop: int = 10
    warn_sec: int = 5
    warn_far_sec: int = 90
    warn_show_m: int = 200
    warn_far_m: int = 500
    kdc_sec: int = 60
    kdc_far_sec: int = 120
    kdc_far_m: int = 1000

    time_s: float = 0.0
    truth: int = 50
    limit_file: int = 50
    stable: int = 50
    road: str = "Nguyen Quyen"
    turn_m: int = 800
    shown_road: str = "Nguyen Quyen"
    shown_m: int = 800
    saved_road: str | None = None
    saved_m: int | None = None

    warns: list[WarnItem] = field(default_factory=lambda: [WarnItem() for _ in range(3)])
    warn_tick: int = 0
    warning: bool = False
    keep_frames: bool = False
    blink_phases: list[tuple[int, float]] = field(default_factory=list)
    blink_left: float = 0.0
    log: list[str] = field(default_factory=list)
    frames: list[HudFrame] = field(default_factory=list)

    def note(self, text: str) -> None:
        self.log.append(f"{self.time_s:6.1f}s  {text}")

    def snapshot(self, note: str = "") -> HudFrame:
        sign_hidden = self.limit_file == 0
        guide_hidden = sign_hidden and not self.patched_lib
        guide_visible = (not guide_hidden) and self.shown_m <= GUIDE_SHOW_M
        frame = HudFrame(
            time_s=self.time_s,
            limit_file=self.limit_file,
            sign="" if sign_hidden else str(self.limit_file),
            guide_visible=guide_visible,
            distance_m=self.shown_m,
            road=self.shown_road if guide_visible else "",
            note=note,
        )
        self.frames.append(frame)
        return frame

    def hud(self) -> HudFrame:
        return self.snapshot()

    def set_route(self, road: str, turn_m: int) -> None:
        self.road = road
        self.turn_m = turn_m
        if self.saved_road is None:
            self.shown_road = road
            self.shown_m = turn_m
        else:
            self.saved_road = road
            self.saved_m = turn_m
        self.note(f"route {road} {turn_m}m")

    def set_limit(self, value: int) -> None:
        self.truth = value
        if not self.warning and not self.blink_phases:
            self.limit_file = value
        self.note(f"H50 limit {value}")

    def add_speed_warn(self, speed: int, dist: int) -> None:
        self._note_alert(0, speed, dist)
        self.note(f"warn f0 {speed} km/h {dist}m")

    def add_kdc(self, dist: int, kind: int = 0x05) -> None:
        self._note_alert(1, 0, dist)
        self.note(f"kdc 0x{kind:02x} {dist}m")

    def _active(self) -> list[WarnItem]:
        return [w for w in self.warns if w.on]

    def _turn_is_far(self) -> bool:
        dist = self.saved_m if self.saved_m is not None and self._road_marked() else self.shown_m
        return dist > self.warn_far_m

    def _road_marked(self) -> bool:
        return WARN_MARK in self.shown_road or KDC_MARK in self.shown_road

    def _note_alert(self, kind: int, speed: int, dist: int) -> None:
        for item in self.warns:
            if item.on and item.kind == kind and (kind == 1 or item.speed == speed) and dist <= item.dist + 80:
                item.dist = dist
                item.live = True
                item.silent = 0
                item.gone = 0
                if kind == 1 and dist > self.kdc_far_m:
                    item.hold = self.kdc_far_sec
                return
        slot = next((w for w in self.warns if not w.on), None)
        if slot is None:
            return
        slot.on = True
        slot.kind = kind
        slot.speed = speed
        slot.dist = dist
        slot.far = self._turn_is_far()
        slot.hold = self.kdc_far_sec if kind == 1 and dist > self.kdc_far_m else self.kdc_sec
        slot.age = 0
        slot.silent = 0
        slot.gone = 0
        slot.live = True
        if not self.warning:
            self.warning = True
            self.warn_tick = 0
            self.blink_phases.clear()
            self.limit_file = self.truth
            self.note("warn start")

    def _pick(self) -> WarnItem | None:
        active = self._active()
        if not active:
            return None
        if len(active) == 1:
            return active[0]
        return active[(self.warn_tick // 2) % len(active)]

    def _paint(self, item: WarnItem) -> None:
        if self.saved_road is None:
            self.saved_road = self.road
            self.saved_m = self.turn_m
        if item.kind == 1:
            text = f"{KDC_MARK} - {item.dist}m"
        else:
            text = f"{item.speed} km/h - {item.dist}m"
        dist = self.saved_m if self.saved_m is not None else self.turn_m
        shown = self.warn_show_m if dist > self.warn_far_m else dist
        if self.shown_road == text and (dist <= self.warn_far_m or self.shown_m == self.warn_show_m):
            self.shown_m = shown
            return
        self.shown_road = text
        self.shown_m = shown

    def _restore_route(self) -> None:
        if self.saved_road is not None:
            self.shown_road = self.saved_road
            self.shown_m = self.saved_m if self.saved_m is not None else self.turn_m
        self.saved_road = None
        self.saved_m = None

    def _expire(self) -> None:
        for item in self.warns:
            if not item.on:
                continue
            if item.live:
                item.silent = 0
                item.gone = 0
            else:
                item.silent += 1
            item.live = False
            if item.kind == 1:
                if item.age >= item.hold * 2:
                    item.on = False
                    self.note("kdc stop, timeout")
                    continue
                if item.silent >= 6:
                    item.on = False
                    self.note("kdc stop")
                continue
            if not item.far and item.age >= self.warn_sec * 2:
                item.on = False
                self.note(f"warn stop {item.speed} km/h")
                continue
            if item.far and self.truth == item.speed:
                item.on = False
                self.note(f"warn stop, limit {item.speed}")
                continue
            if item.far and item.silent >= 6:
                item.gone += 1
                if item.gone >= self.warn_far_sec * 2:
                    item.on = False
                    self.note(f"warn stop, timeout {item.speed}")

    def _start_blink(self, previous: int, nxt: int) -> None:
        drop = previous - nxt
        times = self.blinks_big if drop > self.big_drop else self.blinks
        zeros = self.blinks_zero_big if drop > self.big_drop else self.blinks_zero
        phases: list[tuple[int, float]] = []
        for _ in range(times):
            phases.append((previous, 1.0))
            phases.append((nxt, 1.0))
        for _ in range(zeros):
            phases.append((0, 1.0))
            phases.append((nxt, 1.0))
        self.blink_phases = phases
        value, dur = self.blink_phases.pop(0)
        self.limit_file = value
        self.blink_left = dur
        self.note(f"blink {nxt} (from {previous}, {times} times, {zeros} zero)")

    def step(self, dt: float = 0.5) -> HudFrame:
        self.time_s += dt
        if self.warning:
            if self.keep_frames:
                for item in self.warns:
                    if item.on:
                        item.live = True
            self._expire()
            item = self._pick()
            if item is None:
                self.warning = False
                self.limit_file = self.truth
                self._restore_route()
                self.note("warn done")
            else:
                self._paint(item)
                self.limit_file = self.truth
                self.warn_tick += 1
                for warn in self.warns:
                    if warn.on:
                        warn.age += 1
            return self.snapshot()

        if self.blink_phases or self.blink_left > 0:
            if self.truth != self.stable:
                self.blink_phases.clear()
                self.blink_left = 0
                self.stable = self.truth
                self.limit_file = self.truth
                self.note("stop blink, H50 changed")
                return self.snapshot()
            self.blink_left -= dt
            if self.blink_left <= 0:
                if self.blink_phases:
                    value, dur = self.blink_phases.pop(0)
                    self.limit_file = value
                    self.blink_left = dur
                else:
                    self.limit_file = self.truth
                    self.note(f"blink done {self.truth}")
            return self.snapshot()

        if self.truth != self.stable:
            previous = self.stable
            self.stable = self.truth
            if self.truth > previous:
                self.limit_file = self.truth
                self.note(f"limit up {self.truth} (from {previous})")
            else:
                self._start_blink(previous, self.truth)
        else:
            self.limit_file = self.truth
        return self.snapshot()

    def run_for(self, seconds: float, dt: float = 0.5) -> list[HudFrame]:
        out = []
        left = seconds
        while left > 1e-9:
            step = dt if left > dt else left
            out.append(self.step(step))
            left -= step
        return out


def self_test() -> None:
    sim = HudSim()
    sim.set_route("Nguyen Quyen", 800)
    sim.set_limit(50)
    sim.run_for(1)
    assert sim.hud().sign == "50"
    assert not sim.hud().guide_visible

    sim.set_limit(60)
    sim.run_for(1)
    assert sim.limit_file == 60
    assert "limit up 60" in "\n".join(sim.log)

    sim.set_limit(50)
    seen = []
    zeros = 0
    for frame in sim.run_for(12):
        seen.append(frame.limit_file)
        if frame.limit_file == 0:
            zeros += 1
            assert not frame.guide_visible
    assert 60 in seen and 50 in seen and 0 in seen
    assert sim.limit_file == 50
    assert "blink 50 (from 60, 3 times, 2 zero)" in "\n".join(sim.log)

    sim = HudSim()
    sim.set_route("Nguyen Quyen", 200)
    sim.set_limit(80)
    sim.stable = 80
    sim.limit_file = 80
    sim.set_limit(50)
    zeros = 0
    hidden = 0
    for frame in sim.run_for(22):
        if frame.limit_file == 0:
            zeros += 1
            if not frame.guide_visible:
                hidden += 1
    assert "blink 50 (from 80, 5 times, 5 zero)" in "\n".join(sim.log)
    assert zeros >= 5
    assert hidden == zeros
    assert sim.limit_file == 50
    assert sim.hud().guide_visible

    patched = HudSim(patched_lib=True)
    patched.set_route("Nguyen Quyen", 200)
    patched.set_limit(80)
    patched.stable = 80
    patched.limit_file = 80
    patched.set_limit(50)
    kept = 0
    for frame in patched.run_for(22):
        if frame.limit_file == 0 and frame.guide_visible:
            kept += 1
    assert kept > 0

    sim = HudSim()
    sim.set_route("Nguyen Quyen", 800)
    sim.set_limit(50)
    sim.add_speed_warn(60, 421)
    frames = sim.run_for(1)
    assert any(f.road == "60 km/h - 421m" and f.distance_m == 200 and f.sign == "50" for f in frames)
    sim.set_limit(60)
    sim.run_for(1)
    assert sim.shown_road == "Nguyen Quyen"
    assert sim.shown_m == 800

    sim = HudSim()
    sim.set_route("Nguyen Quyen", 200)
    sim.set_limit(50)
    sim.add_speed_warn(60, 421)
    sim.add_speed_warn(80, 244)
    roads = {f.road for f in sim.run_for(4)}
    assert "60 km/h - 421m" in roads
    assert "80 km/h - 244m" in roads
    assert all(f.sign == "50" for f in sim.frames if f.sign)

    sim = HudSim()
    sim.set_route("Nguyen Quyen", 200)
    sim.add_kdc(396)
    sim.run_for(1)
    assert sim.shown_road == "Khu dan cu - 396m"
    sim.run_for(4)
    assert sim.shown_road == "Nguyen Quyen"

    print("SELF TEST OK")


def run_gui() -> None:
    import tkinter as tk
    from tkinter import ttk

    sim = HudSim()
    root = tk.Tk()
    root.title("Mo phong HUD spl-blink")
    root.configure(bg="#111")

    hud = tk.Canvas(root, width=520, height=280, bg="#050505", highlightthickness=0)
    hud.grid(row=0, column=0, rowspan=2, padx=12, pady=12)

    side = ttk.Frame(root)
    side.grid(row=0, column=1, sticky="nsew", padx=8, pady=8)

    status = tk.StringVar(value="")
    ttk.Label(side, textvariable=status).grid(row=0, column=0, columnspan=2, sticky="w")

    patched = tk.BooleanVar(value=False)
    keep_frames = tk.BooleanVar(value=True)
    speed = tk.IntVar(value=50)
    turn = tk.IntVar(value=800)
    road = tk.StringVar(value="Nguyen Quyen")
    warn_speed = tk.IntVar(value=60)
    warn_dist = tk.IntVar(value=421)
    kdc_dist = tk.IntVar(value=396)
    rate = tk.DoubleVar(value=1.0)
    running = {"on": True}

    def apply_inputs() -> None:
        sim.patched_lib = patched.get()
        sim.keep_frames = keep_frames.get()
        sim.set_route(road.get().strip() or "Nguyen Quyen", int(turn.get()))

    def draw() -> None:
        frame = sim.frames[-1] if sim.frames else sim.snapshot()
        hud.delete("all")
        hud.create_rectangle(8, 8, 512, 272, outline="#333")
        if frame.sign:
            hud.create_oval(36, 36, 156, 156, outline="#f2f2f2", width=6)
            hud.create_text(96, 96, text=frame.sign, fill="#f2f2f2", font=("Segoe UI", 36, "bold"))
        else:
            hud.create_oval(36, 36, 156, 156, outline="#333", width=2)
            hud.create_text(96, 96, text="", fill="#333")
        if frame.guide_visible:
            hud.create_polygon(250, 70, 290, 110, 250, 150, 230, 150, 230, 70, fill="#f2f2f2")
            hud.create_text(360, 90, text=f"{frame.distance_m} m", fill="#f2f2f2", font=("Segoe UI", 22, "bold"))
            hud.create_text(300, 200, text=frame.road, fill="#f2f2f2", font=("Segoe UI", 16), anchor="w")
        else:
            hud.create_text(300, 140, text="Chi duong an", fill="#666", font=("Segoe UI", 14))
        lib = "thu vien va" if sim.patched_lib else "thu vien goc"
        status.set(
            f"{sim.time_s:5.1f}s   file {sim.limit_file}   H50 {sim.truth}   {lib}"
        )
        log.delete("1.0", "end")
        log.insert("end", "\n".join(sim.log[-18:]))

    def tick() -> None:
        if running["on"]:
            sim.patched_lib = patched.get()
            sim.keep_frames = keep_frames.get()
            steps = max(1, int(rate.get()))
            for _ in range(steps):
                sim.step(0.5)
            draw()
        root.after(500, tick)

    def change_limit() -> None:
        apply_inputs()
        sim.set_limit(int(speed.get()))
        draw()

    row = 1
    ttk.Checkbutton(side, text="Thu vien HUD da va (0 van giu chi duong)", variable=patched,
                    command=lambda: setattr(sim, "patched_lib", patched.get())).grid(row=row, column=0, columnspan=2, sticky="w")
    row += 1
    ttk.Checkbutton(side, text="H50 van gui khung canh bao", variable=keep_frames,
                    command=lambda: setattr(sim, "keep_frames", keep_frames.get())).grid(row=row, column=0, columnspan=2, sticky="w")
    row += 1
    ttk.Label(side, text="Ten duong").grid(row=row, column=0, sticky="w")
    ttk.Entry(side, textvariable=road, width=22).grid(row=row, column=1, sticky="w")
    row += 1
    ttk.Label(side, text="Khoang cach re (m)").grid(row=row, column=0, sticky="w")
    ttk.Entry(side, textvariable=turn, width=8).grid(row=row, column=1, sticky="w")
    row += 1
    ttk.Button(side, text="Cap nhat lo trinh", command=lambda: (apply_inputs(), draw())).grid(row=row, column=0, columnspan=2, sticky="ew")
    row += 1
    ttk.Label(side, text="Gioi han H50").grid(row=row, column=0, sticky="w")
    ttk.Entry(side, textvariable=speed, width=8).grid(row=row, column=1, sticky="w")
    row += 1
    ttk.Button(side, text="Doi gioi han", command=change_limit).grid(row=row, column=0, columnspan=2, sticky="ew")
    row += 1
    ttk.Label(side, text="Canh bao km/h").grid(row=row, column=0, sticky="w")
    ttk.Entry(side, textvariable=warn_speed, width=8).grid(row=row, column=1, sticky="w")
    row += 1
    ttk.Label(side, text="Canh bao cach (m)").grid(row=row, column=0, sticky="w")
    ttk.Entry(side, textvariable=warn_dist, width=8).grid(row=row, column=1, sticky="w")
    row += 1
    ttk.Button(side, text="Gui canh bao toc do", command=lambda: (apply_inputs(), sim.add_speed_warn(int(warn_speed.get()), int(warn_dist.get())), draw())).grid(row=row, column=0, columnspan=2, sticky="ew")
    row += 1
    ttk.Label(side, text="Khu dan cu (m)").grid(row=row, column=0, sticky="w")
    ttk.Entry(side, textvariable=kdc_dist, width=8).grid(row=row, column=1, sticky="w")
    row += 1
    ttk.Button(side, text="Gui bien khu dan cu", command=lambda: (apply_inputs(), sim.add_kdc(int(kdc_dist.get())), draw())).grid(row=row, column=0, columnspan=2, sticky="ew")
    row += 1
    ttk.Label(side, text="Toc do mo phong").grid(row=row, column=0, sticky="w")
    ttk.Scale(side, from_=1, to=8, variable=rate, orient="horizontal").grid(row=row, column=1, sticky="ew")
    row += 1
    ttk.Button(side, text="Tam dung / tiep tuc", command=lambda: running.update(on=not running["on"])).grid(row=row, column=0, columnspan=2, sticky="ew")

    log = tk.Text(root, width=64, height=16, bg="#1b1b1b", fg="#ddd")
    log.grid(row=1, column=1, padx=8, pady=8, sticky="nsew")

    sim.keep_frames = True
    sim.snapshot("start")
    draw()
    tick()
    root.mainloop()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    run_gui()
    return 0


if __name__ == "__main__":
    sys.exit(main())
