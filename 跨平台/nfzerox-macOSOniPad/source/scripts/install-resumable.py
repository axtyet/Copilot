#!/usr/bin/env python3
"""Resumable, batch-synced tar streamer for ipad_ramdiskd with auto USB reset.

Streams a PAX/ustar .tar file over direct USB-NCM IPv6 (--host) or iproxy in
entry-boundary batches (default 128 MiB / 2000 entries). After each batch it
waits for `OK UNTAR` + `SYNC` and checkpoints the exact file offset. If the
iPad's USB controller wedges (BrokenPipeError / TimeoutError), it automatically
runs `scripts/usbreset_12ac` (IOKit USBDeviceReEnumerate), waits for the link
to come back, remounts, and resumes from the last checkpoint with zero manual
replugging.
"""

from __future__ import annotations

import argparse
import os
import re
import socket
import subprocess
import sys
import time
from pathlib import Path


def recv_line(sock: socket.socket) -> str:
    buf = bytearray()
    while not buf.endswith(b"\n"):
        ch = sock.recv(1)
        if not ch:
            break
        buf.extend(ch)
    return buf.decode("utf-8", errors="replace").rstrip("\r\n")


def run_until_exit(sock: socket.socket, cmd: str) -> tuple[int, str]:
    sock.sendall((cmd + "\n").encode("utf-8"))
    lines: list[str] = []
    while True:
        buf = bytearray()
        while not buf.endswith(b"\n"):
            ch = sock.recv(1)
            if not ch:
                break
            buf.extend(ch)
        if not buf:
            return 1, "\n".join(lines)
        line = buf.decode("utf-8", errors="replace").rstrip("\r\n")
        if line.startswith("EXIT "):
            return int(line.split()[1]), "\n".join(lines)
        if line.startswith("ERR "):
            return 1, line
        lines.append(line)


def connect_target(port: int, host: str | None = None, io_timeout: float = 45.0) -> tuple[socket.socket, subprocess.Popen | None]:
    if host:
        last_err = None
        for _ in range(15):
            try:
                ai = socket.getaddrinfo(host, port, socket.AF_UNSPEC, socket.SOCK_STREAM)[0]
                sock = socket.socket(ai[0], ai[1], ai[2])
                sock.settimeout(10.0)
                sock.connect(ai[4])
                sock.sendall(b"PING\n")
                pong = recv_line(sock)
                if pong.startswith("PONG"):
                    sock.settimeout(io_timeout)
                    return sock, None
                sock.close()
                last_err = RuntimeError(f"bad PING reply: {pong!r}")
            except OSError as e:
                last_err = e
            time.sleep(1.0)
        raise ConnectionError(f"Could not connect to [{host}]:{port}: {last_err}")

    proc = subprocess.Popen(
        ["iproxy", str(port), "2222"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    time.sleep(0.8)
    last_err = None
    for _ in range(15):
        try:
            sock = socket.create_connection(("127.0.0.1", port), timeout=10)
            sock.sendall(b"PING\n")
            pong = recv_line(sock)
            if pong.startswith("PONG"):
                sock.settimeout(io_timeout)
                return sock, proc
            sock.close()
        except OSError as e:
            last_err = e
            time.sleep(0.5)
    proc.terminate()
    raise ConnectionError(f"Could not connect to ipad_ramdiskd on 127.0.0.1:{port}: {last_err or 'no answer'}")


def usb_soft_reset(reset_bin: Path) -> None:
    if reset_bin.is_file():
        print(f"  [auto-reset] running {reset_bin.name} ...", flush=True)
        subprocess.run([str(reset_bin)], check=False)
        time.sleep(2.5)
    else:
        time.sleep(2.0)


def parse_octal(b: bytes) -> int:
    i = 0
    n = len(b)
    while i < n and b[i] in (0, 32):
        i += 1
    if i < n and (b[i] & 0x80):
        v = b[i] & 0x7F
        i += 1
        while i < n:
            v = (v << 8) | b[i]
            i += 1
        return v
    v = 0
    while i < n and 48 <= b[i] <= 55:
        v = (v << 3) | (b[i] - 48)
        i += 1
    return v


def parse_pax_size(ebuf: bytes) -> int | None:
    cur = 0
    end = len(ebuf)
    pax_size = None
    while cur < end:
        sp = ebuf.find(b" ", cur)
        if sp < 0:
            break
        try:
            rec_len = int(ebuf[cur:sp])
        except ValueError:
            break
        if rec_len <= 0 or cur + rec_len > end:
            break
        rec = ebuf[sp + 1 : cur + rec_len]
        if rec.endswith(b"\n"):
            rec = rec[:-1]
        if rec.startswith(b"size="):
            try:
                pax_size = int(rec[5:])
            except ValueError:
                pass
        cur += rec_len
    return pax_size


def send_paced(
    sock: socket.socket,
    data: bytes,
    chunk_sz: int,
    max_bps: float,
    state: dict,
) -> None:
    mv = memoryview(data)
    off = 0
    n = len(data)
    while off < n:
        end = min(off + chunk_sz, n)
        sock.sendall(mv[off:end])
        sent_now = end - off
        off = end
        state["batch_sent"] += sent_now
        state["total_sent"] += sent_now
        if max_bps > 0:
            target_t = state["batch_sent"] / max_bps
            sleep_s = target_t - (time.monotonic() - state["batch_t0"])
            if sleep_s > 0.002:
                time.sleep(sleep_s)
        if state["total_sent"] >= state["next_report"]:
            state["next_report"] += 64 * 1024 * 1024
            mb = state["total_sent"] / (1024 * 1024)
            total_mb = state["total_size"] / (1024 * 1024)
            elapsed = max(0.1, time.monotonic() - state["t0"])
            session_mb = (state["total_sent"] - state["start_off"]) / (1024 * 1024)
            rate = session_mb / elapsed
            pct = (100.0 * state["total_sent"] / state["total_size"]) if state["total_size"] > 0 else 0.0
            rem_s = int((total_mb - mb) / max(0.1, rate))
            eta = f"{rem_s // 60}m {rem_s % 60:02d}s" if rem_s >= 60 else f"{rem_s}s"
            print(
                f"    streamed {mb:.0f} / {total_mb:.0f} MiB "
                f"({pct:.1f}%, {rate:.1f} MiB/s, ~{eta} remaining)...",
                flush=True,
            )


def main() -> None:
    ap = argparse.ArgumentParser(description="Resumable batch-synced tar installer with auto USB reset")
    ap.add_argument("tar_file", type=Path)
    ap.add_argument("target_dev", help="e.g. /dev/disk1s9")
    ap.add_argument("--mnt", default="/mnt1")
    ap.add_argument("--host", default=None, help="Direct IPv6/IPv4 host (e.g. fe80::...%%anri1) to bypass usbmuxd")
    ap.add_argument("--port", type=int, default=2222)
    ap.add_argument("--mbps", type=float, default=float(os.environ.get("MACOSONIPAD_USB_MBPS", "0")))
    ap.add_argument("--chunk", type=int, default=int(os.environ.get("MACOSONIPAD_USB_CHUNK", "65536")))
    ap.add_argument("--batch-mb", type=int, default=int(os.environ.get("MACOSONIPAD_BATCH_MB", "128")))
    ap.add_argument("--batch-entries", type=int, default=int(os.environ.get("MACOSONIPAD_BATCH_ENTRIES", "2000")))
    ap.add_argument("--max-eps", type=float, default=float(os.environ.get("MACOSONIPAD_MAX_EPS", "0")))
    ap.add_argument("--max-retries", type=int, default=300)
    ap.add_argument("--reset", action="store_true", help="Ignore existing checkpoint and start from byte 0")
    args = ap.parse_args()

    tar_path: Path = args.tar_file
    total_size = tar_path.stat().st_size
    dev_tag = re.sub(r"[^A-Za-z0-9_.-]+", "_", args.target_dev.strip("/"))
    ckpt = tar_path.parent / f".resume_{dev_tag}_{tar_path.name}.offset"
    reset_bin = Path(__file__).resolve().parent / "usbreset_12ac"

    if args.reset and ckpt.exists():
        ckpt.unlink()

    overall_t0 = time.monotonic()
    initial_off = 0
    if ckpt.exists():
        try:
            initial_off = int(ckpt.read_text().strip())
        except ValueError:
            initial_off = 0

    max_bps = args.mbps * 1024 * 1024 if args.mbps > 0 else 0.0
    batch_limit = args.batch_mb * 1024 * 1024
    resets = 0
    batch_num = 0

    for attempt in range(args.max_retries + 1):
        start_off = 0
        if ckpt.exists():
            try:
                start_off = int(ckpt.read_text().strip())
            except ValueError:
                start_off = 0
        if start_off >= total_size:
            break

        sock = None
        proc = None
        try:
            sock, proc = connect_target(args.port, args.host)
            run_until_exit(sock, f"UMOUNT {args.mnt}")
            rc, out = run_until_exit(sock, f"MOUNT {args.target_dev} {args.mnt}")
            if rc != 0:
                raise ConnectionError(f"mount_apfs failed for {args.target_dev}: {out}")

            if attempt == 0:
                print(
                    f"Streaming {tar_path.name} -> {args.target_dev} "
                    f"(from {start_off / (1024*1024):.1f} / {total_size / (1024*1024):.1f} MiB, "
                    f"batches: {args.batch_mb} MiB / {args.batch_entries} entries)...",
                    flush=True,
                )
            else:
                print(
                    f"  [resumed #{resets} @ {start_off / (1024*1024):.1f} / {total_size / (1024*1024):.1f} MiB]",
                    flush=True,
                )

            next_rep = ((start_off // (64 * 1024 * 1024)) + 1) * (64 * 1024 * 1024)
            state = {
                "t0": overall_t0,
                "start_off": initial_off,
                "total_sent": start_off,
                "total_size": total_size,
                "next_report": next_rep,
                "batch_sent": 0,
                "batch_t0": time.monotonic(),
            }

            with tar_path.open("rb") as f:
                f.seek(start_off)
                eof = False
                while not eof:
                    pos_before = f.tell()
                    hdr = f.read(512)
                    if len(hdr) < 512 or hdr == b"\x00" * 512:
                        break
                    f.seek(pos_before)

                    batch_num += 1
                    sock.sendall(f"UNTAR {args.mnt}\n".encode())
                    if recv_line(sock) != "READY":
                        raise ConnectionError(f"Device rejected UNTAR on batch {batch_num}")

                    state["batch_sent"] = 0
                    state["batch_t0"] = time.monotonic()
                    batch_bytes = 0
                    batch_entries = 0
                    pax_size: int | None = None
                    pending_meta = False

                    while True:
                        hdr = f.read(512)
                        if len(hdr) < 512 or hdr == b"\x00" * 512:
                            eof = True
                            break

                        etype = chr(hdr[156])
                        size = (
                            pax_size
                            if (pax_size is not None and etype not in ("x", "L", "K", "g"))
                            else parse_octal(hdr[124:136])
                        )
                        pad = (512 - (size % 512)) % 512
                        payload_total = size + pad

                        send_paced(sock, hdr, args.chunk, max_bps, state)
                        batch_bytes += 512

                        if etype in ("x", "L", "K", "g"):
                            ebuf = f.read(payload_total)
                            if len(ebuf) != payload_total:
                                raise SystemExit("Unexpected EOF inside PAX/GNU header")
                            if etype == "x":
                                ps = parse_pax_size(ebuf[:size])
                                if ps is not None:
                                    pax_size = ps
                            send_paced(sock, ebuf, args.chunk, max_bps, state)
                            batch_bytes += payload_total
                            pending_meta = True
                            continue

                        rem = payload_total
                        while rem > 0:
                            blk = f.read(min(args.chunk, rem))
                            if not blk:
                                raise SystemExit("Unexpected EOF inside tar entry payload")
                            send_paced(sock, blk, args.chunk, max_bps, state)
                            rem -= len(blk)
                            batch_bytes += len(blk)

                        pax_size = None
                        pending_meta = False
                        batch_entries += 1

                        if args.max_eps > 0:
                            target_e = batch_entries / args.max_eps
                            sleep_e = target_e - (time.monotonic() - state["batch_t0"])
                            if sleep_e > 0.002:
                                time.sleep(sleep_e)

                        if (
                            batch_bytes >= batch_limit
                            or (args.batch_entries > 0 and batch_entries >= args.batch_entries)
                        ) and not pending_meta:
                            break

                    sock.sendall(b"\x00" * 1024)
                    resp = recv_line(sock)
                    if not resp.startswith("OK"):
                        raise ConnectionError(f"Device UNTAR failed on batch {batch_num}: {resp or '<EOF>'}")
                    run_until_exit(sock, "SYNC")

                    cur_pos = f.tell()
                    ckpt.write_text(f"{cur_pos}\n")
                    print(
                        f"  [batch {batch_num} synced @ {cur_pos / (1024*1024):.1f} / {total_size / (1024*1024):.1f} MiB, {batch_entries} entries] {resp}",
                        flush=True,
                    )

            run_until_exit(sock, f"UMOUNT {args.mnt}")
            if ckpt.exists():
                ckpt.unlink()
            elapsed = time.monotonic() - overall_t0
            print(f"DONE: {tar_path.name} -> {args.target_dev} in {elapsed:.1f}s (auto-resets: {resets})", flush=True)
            return
        except (OSError, ConnectionError) as e:
            resets += 1
            print(f"  [usb drop #{resets}: {e}] auto-recovering...", flush=True)
            if sock:
                try:
                    sock.close()
                except Exception:
                    pass
                sock = None
            if proc:
                proc.terminate()
                proc = None
            usb_soft_reset(reset_bin)
        finally:
            if sock:
                try:
                    sock.close()
                except Exception:
                    pass
            if proc:
                proc.terminate()

    raise SystemExit(f"Exceeded max retries ({args.max_retries}) for {tar_path.name}")


if __name__ == "__main__":
    main()
