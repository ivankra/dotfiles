#!/usr/bin/env python3
"""
pyperf3 - minimal iperf3-compatible TCP server and client in pure Python.

  server:  pyperf3.py -s [-p 5201] [-i 1] [-1]
  client:  pyperf3.py -c HOST [-p 5201] [-t 10] [-P 1] [-R | --bidir] [-O 0] [-i 1]

Interoperates with the official iperf3 (not with iperf2, which uses another protocol).

Control protocol (TCP, default port 5201):
  client -> 37-byte cookie
  server -> PARAM_EXCHANGE      client -> u32 length + JSON test parameters
  server -> CREATE_STREAMS      client opens data connections, each sends the cookie
  server -> TEST_START, TEST_RUNNING      data flows; client sends TEST_END when done
  server -> EXCHANGE_RESULTS    client sends JSON results, server replies with its own
  server -> DISPLAY_RESULTS     client -> IPERF_DONE
"""
import argparse
import json
import math
import os
import secrets
import select
import socket
import struct
import sys
import time

TEST_START, TEST_RUNNING, TEST_END = 1, 2, 4
PARAM_EXCHANGE, CREATE_STREAMS = 9, 10
SERVER_TERMINATE, CLIENT_TERMINATE = 11, 12
EXCHANGE_RESULTS, DISPLAY_RESULTS, IPERF_DONE = 13, 14, 16
ACCESS_DENIED, SERVER_ERROR = -1, -2

COOKIE_SIZE = 37
IEUNIMP = 13  # iperf3 error code: "not implemented"
BLKSIZE = 128 * 1024


class ProtocolError(Exception):
    pass


# ------------------------------------------------------------------ wire helpers

def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ProtocolError("connection closed by peer")
        buf += chunk
    return bytes(buf)


def send_state(sock, state):
    sock.sendall(struct.pack("b", state))


def recv_state(sock):
    return struct.unpack("b", recv_exact(sock, 1))[0]


def send_json(sock, obj):
    data = json.dumps(obj).encode()
    sock.sendall(struct.pack("!I", len(data)) + data)


def recv_json(sock):
    (n,) = struct.unpack("!I", recv_exact(sock, 4))
    return json.loads(recv_exact(sock, n))


def make_cookie():
    chars = "abcdefghijklmnopqrstuvwxyz234567"
    return "".join(secrets.choice(chars) for _ in range(36)).encode() + b"\0"


def peer_error(state, sock):
    """Turn an unexpected control state into an exception to raise."""
    if state == ACCESS_DENIED:
        return ProtocolError("server is busy running another test")
    if state == SERVER_ERROR:
        ie, err = struct.unpack("!ii", recv_exact(sock, 8))
        return ProtocolError(f"server error (iperf3 error {ie}, errno {err})")
    if state == SERVER_TERMINATE:
        return ProtocolError("server terminated")
    return ProtocolError(f"unexpected state {state}")


# ------------------------------------------------------------------ data transfer

def rate(nbytes, secs):
    bps = nbytes * 8 / max(secs, 1e-9)
    for unit in ("bit/s", "Kbit/s", "Mbit/s", "Gbit/s"):
        if bps < 1000:
            break
        bps /= 1000
    return f"{bps:6.1f} {unit}"


class Stream:
    def __init__(self, sock, index, sender):
        # iperf3 numbers streams 1, 3, 4, 5, ... and both sides must agree
        self.id = 1 if index == 0 else index + 2
        self.sock, self.sender = sock, sender
        self.bytes = self.interval = 0
        self.closed = False
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)


def pump(streams, ctrl, interval, end_time=None, omit=0, listener=None):
    """Send/receive on all streams, printing a line every `interval` seconds (0 = never),
    until end_time passes or a state byte arrives on ctrl. The first `omit` seconds
    are not counted. Returns (state or None, counted seconds)."""
    payload = memoryview(os.urandom(BLKSIZE))
    rbuf = memoryview(bytearray(256 * 1024))
    by_sock = {s.sock: s for s in streams}
    for s in streams:
        s.sock.setblocking(False)
    timeout = ctrl.gettimeout()
    ctrl.setblocking(False)

    def report(now):
        line = [f"{tick - start:5.1f}-{now - start:5.1f} s"]
        for sender in (True, False):
            if any(s.sender == sender for s in streams):
                n = sum(s.interval for s in streams if s.sender == sender)
                line.append(f"{'sent' if sender else 'recv'} {rate(n, now - tick)}")
        print("  ".join(line) + ("  (omitted)" if omitting else ""), flush=True)
        for s in streams:
            s.interval = 0

    start = tick = time.monotonic()
    omitting = omit > 0
    state = None
    try:
        while state is None:
            now = time.monotonic()
            if interval and now >= tick + interval:
                report(now)
                tick = now
            if omitting and now >= start + omit:      # discard warm-up period
                omitting, start, tick = False, now, now
                for s in streams:
                    s.bytes = s.interval = 0
            if end_time is not None and now >= end_time:
                break

            rlist = [ctrl] + [s.sock for s in streams if not s.sender and not s.closed]
            if listener is not None:
                rlist.append(listener)
            wlist = [s.sock for s in streams if s.sender and not s.closed]
            wakes = [t for t in (tick + interval if interval else None, end_time,
                                 start + omit if omitting else None) if t is not None]
            timeout = max(0.0, min(wakes) - now) if wakes else None
            r, w, _ = select.select(rlist, wlist, [], timeout)

            for sock in r:
                if sock is ctrl:
                    b = ctrl.recv(1)
                    if not b:
                        raise ProtocolError("control connection closed")
                    state = struct.unpack("b", b)[0]
                elif sock is listener:
                    reject_busy(listener)
                else:
                    s = by_sock[sock]
                    try:
                        n = sock.recv_into(rbuf)
                    except BlockingIOError:
                        continue
                    except ConnectionError:
                        n = 0
                    s.closed = n == 0
                    s.bytes += n
                    s.interval += n
            for sock in w:
                s = by_sock[sock]
                try:
                    n = sock.send(payload)
                except BlockingIOError:
                    continue
                except ConnectionError:
                    s.closed = True
                    continue
                s.bytes += n
                s.interval += n
        end = time.monotonic()
        if interval and end - tick > 0.1:  # final partial interval
            report(end)
    finally:
        ctrl.setblocking(True)
        ctrl.settimeout(timeout)
    return state, end - start


def results_json(streams, secs):
    has_sender = any(s.sender for s in streams)
    return {
        "cpu_util_total": 0, "cpu_util_user": 0, "cpu_util_system": 0,
        "sender_has_retransmits": 0 if has_sender else -1,
        "streams": [{"id": s.id, "bytes": s.bytes, "retransmits": -1, "jitter": 0,
                     "errors": 0, "packets": 0, "start_time": 0, "end_time": secs}
                    for s in streams],
    }


def print_summary(streams, secs, remote):
    """Totals per direction, using the receiver's count as the true throughput."""
    peer = {r["id"]: r.get("bytes", 0) for r in remote.get("streams", [])}
    print("-" * 50)
    for sender in (True, False):
        group = [s for s in streams if s.sender == sender]
        if not group:
            continue
        mine = sum(s.bytes for s in group)
        theirs = sum(peer.get(s.id, 0) for s in group)
        sent, recv = (mine, theirs) if sender else (theirs, mine)
        label = "local -> remote" if sender else "remote -> local"
        print(f"{label}: sent {sent / 1e6:.1f} MB, received {recv / 1e6:.1f} MB "
              f"in {secs:.1f} s = {rate(recv, secs).strip()}", flush=True)


# ------------------------------------------------------------------ server

def reject_busy(listener):
    s, _ = listener.accept()
    try:
        s.settimeout(1)
        recv_exact(s, COOKIE_SIZE)
        send_state(s, ACCESS_DENIED)
    except (OSError, ProtocolError):
        pass
    finally:
        s.close()


def serve_one(listener, ctrl, interval):
    streams = []
    try:
        ctrl.settimeout(30)
        ctrl.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        cookie = recv_exact(ctrl, COOKIE_SIZE)
        send_state(ctrl, PARAM_EXCHANGE)
        p = recv_json(ctrl)
        if p.get("udp") or p.get("sctp"):
            print("refusing non-TCP test", flush=True)
            send_state(ctrl, SERVER_ERROR)
            ctrl.sendall(struct.pack("!ii", IEUNIMP, 0))
            return

        parallel = int(p.get("parallel", 1))
        bidir = bool(p.get("bidirectional"))
        nstreams = 2 * parallel if bidir else parallel
        send_state(ctrl, CREATE_STREAMS)
        while len(streams) < nstreams:
            if not select.select([listener], [], [], 30)[0]:
                raise ProtocolError("timed out waiting for data connections")
            s, _ = listener.accept()
            try:
                s.settimeout(5)
                c = recv_exact(s, COOKIE_SIZE)
            except (OSError, ProtocolError):
                s.close()
                continue
            if c != cookie:  # some other client while we're busy
                try:
                    send_state(s, ACCESS_DENIED)
                finally:
                    s.close()
                continue
            i = len(streams)
            streams.append(Stream(s, i, i >= parallel if bidir else bool(p.get("reverse"))))

        send_state(ctrl, TEST_START)
        send_state(ctrl, TEST_RUNNING)
        duration, omit = float(p.get("time") or 0), float(p.get("omit") or 0)
        safety = time.monotonic() + duration + omit + 30 if duration else None
        state, secs = pump(streams, ctrl, interval, safety, omit, listener)
        if state == CLIENT_TERMINATE:
            print("client aborted the test", flush=True)
            return
        if state != TEST_END:
            raise ProtocolError("test did not end cleanly")

        send_state(ctrl, EXCHANGE_RESULTS)
        remote = recv_json(ctrl)
        send_json(ctrl, results_json(streams, secs))
        send_state(ctrl, DISPLAY_RESULTS)
        print_summary(streams, secs, remote)
        try:
            recv_state(ctrl)  # IPERF_DONE
        except (OSError, ProtocolError):
            pass
    finally:
        for s in streams:
            s.sock.close()
        ctrl.close()


def run_server(port, interval, one_off):
    try:
        listener = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        listener.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        addr = ("::", port)
    except OSError:
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        addr = ("0.0.0.0", port)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind(addr)
    listener.listen(128)
    print(f"listening on port {port}", flush=True)
    while True:
        ctrl, peer = listener.accept()
        host = peer[0].removeprefix("::ffff:")  # IPv4-mapped address
        print(f"\ntest from {host} port {peer[1]}", flush=True)
        try:
            serve_one(listener, ctrl, interval)
        except (OSError, ProtocolError, ValueError) as e:
            print(f"error: {e}", flush=True)
        if one_off:
            return


# ------------------------------------------------------------------ client

def run_client(host, port, duration, parallel, reverse, bidir, omit, interval):
    ctrl = socket.create_connection((host, port), timeout=30)
    ctrl.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    cookie = make_cookie()
    ctrl.sendall(cookie)
    streams, secs, remote = [], 0.0, {}
    try:
        while True:
            state = recv_state(ctrl)
            if state == PARAM_EXCHANGE:
                params = {"tcp": True, "omit": math.ceil(omit), "time": math.ceil(duration),
                          "num": 0, "blockcount": 0, "parallel": parallel, "len": BLKSIZE,
                          "pacing_timer": 1000, "client_version": "3.17"}
                if reverse:
                    params["reverse"] = True
                if bidir:
                    params["bidirectional"] = True
                send_json(ctrl, params)
            elif state == CREATE_STREAMS:
                # bidir: our sending streams first, then receiving ones (iperf3 order)
                for i in range(2 * parallel if bidir else parallel):
                    s = socket.create_connection((host, port), timeout=30)
                    s.sendall(cookie)
                    streams.append(Stream(s, i, i < parallel if bidir else not reverse))
            elif state == TEST_START:
                what = "sending and receiving" if bidir else "receiving" if reverse else "sending"
                print(f"connected to {host} port {port}, {what} on {parallel} "
                      f"stream{'s' if parallel > 1 else ''} for {duration:g} s"
                      + (f" (+{omit:g} s omitted)" if omit else ""), flush=True)
            elif state == TEST_RUNNING:
                st, secs = pump(streams, ctrl, interval,
                                end_time=time.monotonic() + omit + duration, omit=omit)
                if st is not None:
                    raise peer_error(st, ctrl)
                send_state(ctrl, TEST_END)
            elif state == EXCHANGE_RESULTS:
                send_json(ctrl, results_json(streams, secs))
                remote = recv_json(ctrl)
            elif state == DISPLAY_RESULTS:
                print_summary(streams, secs, remote)
                send_state(ctrl, IPERF_DONE)
                return 0
            else:
                raise peer_error(state, ctrl)
    except KeyboardInterrupt:
        try:
            send_state(ctrl, CLIENT_TERMINATE)
        except OSError:
            pass
        return 1
    finally:
        for s in streams:
            s.sock.close()
        ctrl.close()


# ------------------------------------------------------------------ main

def main():
    ap = argparse.ArgumentParser(description="Minimal iperf3-compatible TCP server/client.")
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("-s", "--server", action="store_true", help="run as server")
    mode.add_argument("-c", "--client", metavar="HOST", help="run as client, connecting to HOST")
    ap.add_argument("-p", "--port", type=int, default=5201, help="port (default 5201)")
    ap.add_argument("-i", "--interval", type=float, default=1, help="seconds between reports, 0 = none (default 1)")
    ap.add_argument("-1", "--one-off", action="store_true", help="server: handle one test, then exit")
    ap.add_argument("-t", "--time", type=float, default=10, help="client: test length in seconds (default 10)")
    ap.add_argument("-P", "--parallel", type=int, default=1, help="client: number of parallel streams (default 1)")
    ap.add_argument("-O", "--omit", type=float, default=0, help="client: skip the first N seconds of warm-up")
    direction = ap.add_mutually_exclusive_group()
    direction.add_argument("-R", "--reverse", action="store_true", help="client: server sends, client receives")
    direction.add_argument("--bidir", action="store_true", help="client: send and receive at the same time")
    args = ap.parse_args()
    if not 0 < args.port < 65536:
        ap.error("port must be 1-65535")
    if args.time <= 0:
        ap.error("time must be positive")
    if args.parallel < 1 or args.omit < 0 or args.interval < 0:
        ap.error("-P must be at least 1, and -O and -i can't be negative")
    try:
        if args.server:
            run_server(args.port, args.interval, args.one_off)
            return 0
        return run_client(args.client, args.port, args.time, args.parallel,
                          args.reverse, args.bidir, args.omit, args.interval)
    except KeyboardInterrupt:
        return 1
    except (OSError, ProtocolError, ValueError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
