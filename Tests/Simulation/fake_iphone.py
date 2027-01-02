#!/usr/bin/env python3
"""The iPhone's services for RouteSim in the iOS simulator, and the referee of the test.

Takes the requests of FakeBridge.c, moves the location of the simulator accordingly (so every
app in it sees it) and writes down where the iPhone is, twice a second. Like on an iPhone, the
plain service only holds a location while its connection lives, the lasting one without it.

    fake_iphone.py serve <simulator-udid | -> <folder>   # "-": without a simulator
    fake_iphone.py report <folder>

Faults are requested through files in the folder:
    network   "wifi", "cellular" (refuses new connections, keeps old ones) or "offline"
    fault     one of: drop, stall <s>, refuse <s>, motion <n>, late <s> (apps see the location
              later), forget   (removed once read)
    no-image  exists while the developer disk image is not mounted
    timelapse how many times faster the app's clock runs (removed once read)
    mark      free text, appears in the timeline (removed once read)
"""
import json, math, os, re, select, socket, subprocess, sys, threading, time

PORT = 47900
REAL = (52.5219, 13.4132)  # where the phone "really" is


def distance(a, b):
    la1, lo1, la2, lo2 = map(math.radians, (*a, *b))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


class Phone:
    def __init__(self, udid, folder):
        self.udid, self.folder = udid, folder
        self.lock = threading.RLock()
        self.lapse = 1.0  # how many times faster the app's clock runs
        self.holder = None  # None, "lasting" or the connection of the plain service
        self.points, self.speed, self.since = [REAL], 0.0, time.time()
        self.stall = self.refuse = self.late = 0.0
        self.motion_errors = 0
        self.conns = set()
        self.plain = set()  # connections that used the plain service; their end ends the location
        self.heard = None  # when the app last asked for something
        self.log = open(os.path.join(folder, "timeline.jsonl"), "w", buffering=1)
        self.wanted, self.changed = None, threading.Event()
        threading.Thread(target=self.apply, daemon=True).start()

    def position(self):
        left = self.speed * self.lapse * (time.time() - self.since)
        for a, b in zip(self.points, self.points[1:]):
            d = distance(a, b)
            if left < d:
                f = left / d
                return (a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f), self.speed
            left -= d
        return self.points[-1], 0.0

    def note(self, kind, **more):
        pos, speed = self.position()
        entry = dict(t=round(time.time(), 2), kind=kind, lapse=self.lapse, lat=pos[0], lon=pos[1], kmh=round(speed * 3.6, 1),
                     held="no" if self.holder is None else "lasting" if self.holder == "lasting" else "plain", **more)
        self.log.write(json.dumps(entry) + "\n")

    def move(self, points, speed, holder, kind):
        with self.lock:
            before = self.position()[0]
            jump, was = distance(before, points[0]), self.holder
            self.points, self.speed, self.since, self.holder = points, speed, time.time(), holder
            self.note(kind, jump=round(jump, 1), start=was is None)
            self.wanted = (list(points), speed)
            self.changed.set()

    def clear(self, kind):
        with self.lock:
            self.points, self.speed, self.holder = [REAL], 0.0, None
            self.note(kind)
            self.wanted = ([REAL], 0.0)
            self.changed.set()

    def apply(self):
        """Hands the newest state to the simulator. Slower than the requests, so it skips some."""
        last = None
        while True:
            self.changed.wait()
            while time.time() < self.late:
                time.sleep(0.2)
            self.changed.clear()
            points, speed = self.wanted
            speed *= self.lapse
            if self.udid == "-":
                continue
            text = [f"{a:.7f},{b:.7f}" for a, b in points]
            base = ["xcrun", "simctl", "location", self.udid]
            if speed > 0.05 and len(points) > 1:
                command = base + ["start", f"--speed={speed:.2f}", "--interval=1"] + text
            else:
                command = base + ["set", text[0]]
                if command == last:
                    continue  # it is there already
            try:
                subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
                last = command
            except subprocess.TimeoutExpired:
                # A simulator that has just started may take long. Try again with the newest state.
                print("simctl location is slow", flush=True)
                self.changed.set()

    def network(self):
        try:
            return open(os.path.join(self.folder, "network")).read().strip()
        except OSError:
            return "wifi"

    def take(self, name):
        path = os.path.join(self.folder, name)
        try:
            text = open(path).read().strip()
            os.remove(path)
            return text
        except OSError:
            return ""

    def look(self):
        """Writes down what the app is doing while it asks for nothing, in case it hangs."""
        for n in range(6):
            while self.heard is None or time.time() - self.heard < 15:
                time.sleep(1)
            path = os.path.join(self.folder, f"silent-{n}.txt")
            # The app itself, not its widget.
            found = subprocess.run(["pgrep", "-f", "RouteSim.app/RouteSim$"], capture_output=True, text=True).stdout.split()
            self.note("silent app", running=bool(found))
            if found:
                try:
                    subprocess.run(["sample", found[0], "1", "-mayDie", "-file", path],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90)
                except subprocess.TimeoutExpired:
                    pass
            time.sleep(20)

    def watch(self):
        while True:
            fault, mark = self.take("fault"), self.take("mark")
            self.lapse = float(self.take("timelapse") or self.lapse)
            if mark:
                self.note("mark", text=mark)
            if fault:
                self.note("fault", text=fault)
                name, _, value = fault.partition(" ")
                if name == "drop":
                    for c in list(self.conns):
                        c.shutdown(socket.SHUT_RDWR)
                elif name == "stall":
                    self.stall = time.time() + float(value)
                elif name == "late":
                    self.late = time.time() + float(value)
                elif name == "refuse":
                    self.refuse = time.time() + float(value)
                elif name == "motion":
                    self.motion_errors = int(value)
                elif name == "forget":
                    self.clear("forgotten")
            self.note("tick", network=self.network())
            time.sleep(0.5)

    def serve(self, conn):
        self.heard = time.time()
        refused = time.time() < self.refuse or self.network() == "cellular"
        if refused:
            conn.close()
            return
        conn.sendall(b"HELLO\n")
        self.conns.add(conn)
        data = b""
        try:
            while True:
                part = conn.recv(65536)
                if not part:
                    break
                data += part
                self.heard = time.time()
                while b"\n" in data:
                    line, _, data = data.partition(b"\n")
                    while time.time() < self.stall:
                        time.sleep(0.1)
                    seq, _, what = line.decode().partition(" ")
                    conn.sendall(f"{seq} {self.request(conn, what)}\n".encode())
        except OSError:
            pass
        finally:
            self.conns.discard(conn)
            conn.close()
            with self.lock:
                if self.holder is conn or conn in self.plain:
                    self.plain.discard(conn)
                    self.clear("lost with its connection")

    def image_missing(self):
        return os.path.exists(os.path.join(self.folder, "no-image"))

    def request(self, conn, what):
        words = what.split()
        if words[0] == "IMAGE":
            return int(self.image_missing())
        if words[0] == "MOUNT":
            # Apple signs the image over the internet.
            if self.network() == "offline":
                self.note("mount failed, no internet")
                return 1
            time.sleep(2)
            self.take("no-image")
            self.note("mounted")
            return 0
        if words[0] in ("SET", "PLAY") and self.image_missing():
            return 5  # the image brings these services
        coordinates = [tuple(map(float, w.split(","))) for w in words if "," in w]
        if words[0] == "SET":
            if words[1] != "lasting":
                self.plain.add(conn)
            self.move(coordinates, 0.0, "lasting" if words[1] == "lasting" else conn, "set")
        elif words[0] == "PLAY":
            if self.motion_errors > 0:
                self.motion_errors -= 1
                return 7
            self.move(coordinates, float(words[1]), "lasting", "play")
        elif words[0] == "CLEAR":
            self.clear("cleared")
        elif words[0] == "RESET":
            with self.lock:
                if self.holder is conn or conn in self.plain:
                    self.plain.discard(conn)
                    self.clear("lost with its connection")
        return 0


def serve(udid, folder):
    os.makedirs(folder, exist_ok=True)
    phone = Phone(udid, folder)
    phone.clear("begin")
    threading.Thread(target=phone.watch, daemon=True).start()
    if udid != "-":
        threading.Thread(target=phone.look, daemon=True).start()
    server = socket.socket()
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", PORT))
    server.listen(16)
    while True:
        conn, _ = server.accept()
        threading.Thread(target=phone.serve, args=(conn,), daemon=True).start()


def report(folder):
    entries = [json.loads(l) for l in open(os.path.join(folder, "timeline.jsonl"))]
    begin = entries[0]["t"]
    problems, lines = [], []
    say = lines.append

    def clock(t):
        return f"{int(t - begin) // 60:02d}:{int(t - begin) % 60:02d}"

    marks = [e for e in entries if e["kind"] == "mark"]
    wanted = {"start": None, "stop": None}
    for e in marks:
        if e["text"].startswith("simulation runs"):
            wanted["start"] = e["t"]
        if e["text"].startswith("stop pressed"):
            wanted["stop"] = e["t"]
    if not wanted["start"] or not wanted["stop"]:
        problems.append("Der Ablauf wurde nicht bis zum Ende durchlaufen.")
    start, stop = wanted["start"] or begin, wanted["stop"] or entries[-1]["t"]
    run = [e for e in entries if start <= e["t"] <= stop]
    forgets = [e["t"] for e in run if e["kind"] == "forgotten"]

    # 1. The real location must never show through.
    hole, holes = None, []
    for e in run:
        if e["held"] == "no" and hole is None:
            hole = e
        if e["held"] != "no" and hole is not None:
            holes.append((hole, e["t"] - hole["t"]))
            hole = None
    if hole is not None:
        holes.append((hole, stop - hole["t"]))
    for e, seconds in holes:
        caused = any(abs(e["t"] - t) < 1 for t in forgets)
        text = f"{clock(e['t'])} echter Standort für {seconds:.1f} s sichtbar ({'absichtlich ausgelöst' if caused else e['kind']})"
        (say if caused and seconds < 15 else problems.append)(text)

    # 2. The location must not jump.
    worst = 0
    for e in run:
        if e["kind"] in ("set", "play") and not e["start"]:
            # In a time-lapse the delay of the requests counts many times.
            allowed = 25 + (3 if e["lapse"] == 1 else 1.5 * e["lapse"]) * e["kmh"] / 3.6
            worst = max(worst, e["jump"])
            if e["jump"] > allowed:
                problems.append(f"{clock(e['t'])} Sprung um {e['jump']:.0f} m bei {e['kmh']:.0f} km/h")

    # 3. What happened in each part?
    say("")
    say("| Zeit | Abschnitt | Strecke | Höchsttempo | längster Stillstand |")
    say("|---|---|---|---|---|")
    edges = marks + [dict(t=entries[-1]["t"], text="end")]
    for a, b in zip(edges, edges[1:]):
        part = [e for e in entries if a["t"] <= e["t"] <= b["t"] and e["kind"] == "tick"]
        # A hole is judged above. What counts here is whether the place is the same after it.
        part = [e for e in part if e["held"] != "no"] or part
        way = sum(distance((p["lat"], p["lon"]), (q["lat"], q["lon"])) for p, q in zip(part, part[1:]))
        still, longest = None, 0
        for e in part:
            if e["kmh"] < 0.5:
                still = still if still is not None else e["t"]
                longest = max(longest, e["t"] - still)
            else:
                still = None
        top = max((e["kmh"] for e in part), default=0)
        say(f"| {clock(a['t'])}–{clock(b['t'])} | {a['text']} | {way:.0f} m | {top:.0f} km/h | {longest:.0f} s |")
        need = re.search(r"\[needs (\d+) m\]", a["text"])
        if need and way < int(need[1]):
            problems.append(f"„{a['text']}“: nur {way:.0f} m gefahren")
        if "[stands]" in a["text"] and way > 30:
            problems.append(f"„{a['text']}“: hat sich {way:.0f} m bewegt")
    say("")
    faults = [f"{clock(e['t'])} {e['text']}" for e in run if e["kind"] == "fault"]
    lapse = max(e["lapse"] for e in entries)
    say((f"{lapse:.0f}-facher Zeitraffer, {(stop - start) * lapse / 3600:.1f} Stunden in der App. " if lapse > 1 else "") +
        f"Dauer der Simulation: {(stop - start) / 60:.1f} min, größter Sprung: {worst:.0f} m, "
        f"ausgelöste Störungen: {len(faults)} ({', '.join(faults) or 'keine'})")

    # 4. After Stop the real location is back.
    after = [e for e in entries if e["t"] > stop + 20]
    if wanted["stop"] and after and after[-1]["held"] != "no":
        problems.append("Nach „Stopp“ war der echte Standort nicht zurück.")
    text = ["## " + ("Nicht bestanden" if problems else "Bestanden: Der Standort blieb die ganze Zeit erhalten")]
    text += [f"- **{p}**" for p in problems] + lines
    print("\n".join(text))
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    serve(*sys.argv[2:4]) if sys.argv[1] == "serve" else report(sys.argv[2])
