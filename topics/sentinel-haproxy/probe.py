"""Failover probe. Runs inside the compose network; run.sh pipes it in on stdin.

Two writers go through HAProxy: "pooled" keeps one connection open, "fresh"
opens a new connection for every write. A poller asks every node for its role.
At the end, every acknowledged write is looked up on the current primary.
Standard library only. Output on stdout: "E,..." events and "S,..." summary rows.
"""
import socket
import sys
import threading
import time

DURATION = float(sys.argv[1])
INTERVAL = 0.02
NODES = ["redis-1", "redis-2", "redis-3"]
T0 = time.monotonic()
lock = threading.Lock()


def now():
    return time.monotonic() - T0


def emit(kind, *cols):
    with lock:
        print(",".join([kind, *(str(c).replace(",", ";") for c in cols)]), flush=True)


class RedisError(Exception):
    pass


class Conn:
    def __init__(self, host, timeout=1.0):
        self.s = socket.create_connection((host, 6379), timeout)
        self.f = self.s.makefile("rb")

    def cmd(self, *args):
        out = b"*%d\r\n" % len(args)
        for a in args:
            b = str(a).encode()
            out += b"$%d\r\n%s\r\n" % (len(b), b)
        self.s.sendall(out)
        return self.read()

    def read(self):
        line = self.f.readline()
        if not line.endswith(b"\r\n"):
            raise ConnectionError("closed")
        t, v = line[:1], line[1:-2]
        if t == b"-":
            raise RedisError(v.decode())
        if t == b"$":
            n = int(v)
            if n < 0:
                return None
            data = self.f.read(n + 2)
            if len(data) != n + 2:
                raise ConnectionError("closed")
            return data[:-2].decode()
        if t == b"*":
            return [self.read() for _ in range(int(v))]
        return v.decode()

    def close(self):
        self.f.close()
        self.s.close()


class Writer(threading.Thread):
    def __init__(self, name, pooled):
        super().__init__()
        self.wname, self.pooled = name, pooled
        self.acked = []       # (time, key, node)
        self.failed = 0
        self.errors = {}

    def run(self):
        conn, node, last, i = None, None, None, 0
        while now() < DURATION:
            i += 1
            key = f"{self.wname}:{i}"
            try:
                if conn is None:
                    conn = Conn("haproxy")
                    node = f"redis-{conn.cmd('CONFIG', 'GET', 'replica-announce-ip')[1][-1]}"
                conn.cmd("SET", key, i)
                self.acked.append((now(), key, node))
                # "fresh" can hop nodes on every write, so log only ok/error for it.
                state = f"ok:{node}" if self.pooled else "ok"
            except (OSError, RedisError) as e:
                self.failed += 1
                err = str(e).split()[0] if isinstance(e, RedisError) else type(e).__name__
                self.errors[err] = self.errors.get(err, 0) + 1
                state = f"error:{err}"
                if conn and not isinstance(e, RedisError):
                    conn.close()
                    conn = None
            if state != last:
                emit("E", f"{now():.3f}", self.wname, state)
                last = state
            if conn and not self.pooled:
                conn.close()
                conn = None
            time.sleep(INTERVAL)


roles = []  # (time, {node: role})


def poll():
    last = {}
    while now() < DURATION:
        cur = {}
        for n in NODES:
            try:
                c = Conn(n, 0.3)
                cur[n] = c.cmd("ROLE")[0]
                c.close()
            except (OSError, RedisError):
                cur[n] = "down"
            if cur[n] != last.get(n):
                emit("E", f"{now():.3f}", n, f"role:{cur[n]}")
        roles.append((now(), cur))
        last = cur
        time.sleep(0.1)


writers = [Writer("pooled", True), Writer("fresh", False)]
poller = threading.Thread(target=poll)
for t in [*writers, poller]:
    t.start()
emit("READY")
for t in [*writers, poller]:
    t.join()

masters = [n for n in NODES if roles[-1][1][n] == "master"]
two = sum(b[0] - a[0] for a, b in zip(roles, roles[1:])
          if list(a[1].values()).count("master") > 1)
emit("S", "all", "final_primary", "+".join(masters) or "none")
emit("S", "all", "two_primaries_s", f"{two:.2f}")
for w in writers:
    times = [0.0] + [a[0] for a in w.acked] + [DURATION]
    gap = max(b - a for a, b in zip(times, times[1:]))
    emit("S", w.wname, "acked", len(w.acked))
    emit("S", w.wname, "failed", w.failed)
    emit("S", w.wname, "longest_gap_s", f"{gap:.2f}")
    emit("S", w.wname, "errors", " ".join(f"{k}={v}" for k, v in sorted(w.errors.items())) or "none")
    if len(masters) == 1:
        c, lost = Conn(masters[0], 5), {}
        for _, key, node in w.acked:
            if c.cmd("GET", key) is None:
                lost[node] = lost.get(node, 0) + 1
        c.close()
        emit("S", w.wname, "acked_but_lost", sum(lost.values()))
        emit("S", w.wname, "lost_by_node", " ".join(f"{k}={v}" for k, v in sorted(lost.items())) or "none")
    else:
        emit("S", w.wname, "acked_but_lost", "unknown")
