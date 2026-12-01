#!/usr/bin/env python3
"""
GMWF biometric reader (ZKTeco, pull mode over port 4370) — redesigned 2026-12-01.

What it does, and nothing more:
  * Reads the device list the GMWF app writes (devices.json). The app is the only
    source of devices; there are no built-in or sample devices.
  * Connects to each device with pyzk (TCP first, then UDP), reads its serial number,
    firmware, clock and attendance log.
  * Sets the device clock to this PC's time when it is off by more than
    `clock_fix_seconds` (default 120 s).
  * Writes NEW punches into the outbox folder as one JSON-lines file per read. The app
    picks those files up, records the punches and uploads them through its normal
    attendance path. This script never talks to the cloud and needs no Firebase key.
  * Writes status.json (one entry per device) so the app can show Online / No reply,
    the serial, the clock drift and the last error.
  * Never clears punches from a device and always re-enables a device it disabled.

A device's "read up to" mark only moves after its outbox file is safely on disk.

Usage (the app passes these):
  python zkteco_sync_service.py --devices <devices.json> --outbox <dir> --state <dir> [--once]
  python zkteco_sync_service.py --probe 192.168.1.201 [--port 4370] [--password 0]
"""

import argparse
import json
import os
import sys
import time
import traceback
from datetime import datetime, timedelta

if sys.platform == "win32" and hasattr(sys.stdout, "reconfigure"):
    try:
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except Exception:
        pass

ENGINE_VERSION = 2

try:
    from zk import ZK  # pyzk
except ImportError:  # reported to the app; it offers "Install packages"
    ZK = None


# ── small helpers ────────────────────────────────────────────────────────────

def log(tag, msg):
    print(f"[{datetime.now().strftime('%H:%M:%S')}] [{tag}] {msg}", flush=True)


def default_state_dir():
    base = os.environ.get("APPDATA") or os.path.expanduser("~")
    return os.path.join(base, "GMWF", "biometric")


def read_json(path, fallback):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return fallback


def write_json_atomic(path, data):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def write_lines_atomic(path, rows):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def safe_call(fn, default=None):
    try:
        return fn()
    except Exception:
        return default


def connect(ip, port, password, timeout):
    """TCP first, then UDP. Returns (conn, transport) or raises the last error."""
    if ZK is None:
        raise RuntimeError("pyzk is not installed (pip install pyzk)")
    last = None
    for force_udp in (False, True):
        try:
            zk = ZK(ip, port=port, timeout=timeout, password=password,
                    force_udp=force_udp, ommit_ping=True)
            return zk.connect(), ("udp" if force_udp else "tcp")
        except Exception as e:  # noqa: BLE001 - every device error is isolated
            last = e
    raise last or RuntimeError("no reply")


def device_info(conn):
    return {
        "serial": safe_call(conn.get_serialnumber, "") or "",
        "firmware": safe_call(conn.get_firmware_version, "") or "",
        "platform": safe_call(conn.get_platform, "") or "",
        "model": safe_call(conn.get_device_name, "") or "",
        "mac": safe_call(conn.get_mac, "") or "",
    }


# ── probe (used by the app's "Test connection" and the add-device wizard) ────

def probe(ip, port, password, timeout):
    out = {"ok": False, "ip": ip, "port": port, "engineVersion": ENGINE_VERSION}
    conn = None
    try:
        conn, transport = connect(ip, port, password, timeout)
        out.update(device_info(conn))
        dev_time = safe_call(conn.get_time)
        if dev_time:
            out["deviceTime"] = dev_time.isoformat()
            out["driftSeconds"] = int((dev_time - datetime.now()).total_seconds())
        safe_call(conn.read_sizes)
        out["users"] = getattr(conn, "users", None)
        out["records"] = getattr(conn, "records", None)
        out["transport"] = transport
        out["ok"] = True
    except Exception as e:  # noqa: BLE001
        out["error"] = str(e) or e.__class__.__name__
    finally:
        if conn:
            safe_call(conn.disconnect)
    print("PROBE_RESULT " + json.dumps(out, ensure_ascii=False), flush=True)
    return 0 if out["ok"] else 2


# ── one device ───────────────────────────────────────────────────────────────

def read_device(dev, cfg, outbox, marks):
    device_id = str(dev.get("deviceId") or "").strip()
    ip = str(dev.get("ip") or "").strip()
    port = int(dev.get("port") or 4370)
    password = int(dev.get("password") or 0)
    name = dev.get("name") or ip
    timeout = int(cfg.get("timeout_seconds") or 8)
    clock_fix = int(cfg.get("clock_fix_seconds") or 120)
    initial_days = int(cfg.get("initial_days") or 90)
    overlap = timedelta(minutes=int(cfg.get("overlap_minutes") or 60))

    status = {
        "deviceId": device_id, "ip": ip, "port": port, "name": name,
        "ok": False, "checkedAt": datetime.now().isoformat(),
    }
    if not device_id or not ip:
        status["error"] = "Device has no id or IP"
        return status

    log("DEVICE", f"{name} ({ip}:{port}) ...")
    conn = None
    disabled = False
    try:
        conn, transport = connect(ip, port, password, timeout)
        status["transport"] = transport
        status.update(device_info(conn))

        # Clock: fix when off by more than clock_fix seconds.
        dev_time = safe_call(conn.get_time)
        if dev_time:
            drift = int((dev_time - datetime.now()).total_seconds())
            status["deviceTime"] = dev_time.isoformat()
            status["driftSeconds"] = drift
            if abs(drift) > clock_fix:
                try:
                    conn.set_time(datetime.now())
                    status["clockFixedAt"] = datetime.now().isoformat()
                    status["clockFixedFrom"] = drift
                    log("CLOCK", f"{name}: clock was {drift:+d}s off, set to PC time")
                except Exception as ce:  # noqa: BLE001
                    status["clockError"] = str(ce)
                    log("WARN", f"{name}: could not set clock: {ce}")

        conn.disable_device()
        disabled = True
        records = conn.get_attendance() or []
        conn.enable_device()
        disabled = False

        status["records"] = len(records)
        mark_raw = marks.get(device_id)
        mark = datetime.fromisoformat(mark_raw) if mark_raw else None
        since = (mark - overlap) if mark else (datetime.now() - timedelta(days=initial_days))

        rows, newest = [], mark
        for a in records:
            ts = getattr(a, "timestamp", None)
            pin = str(getattr(a, "user_id", "") or "").strip()
            if ts is None or not pin or ts < since:
                continue
            rows.append({
                "deviceId": device_id,
                "ip": ip,
                "serial": status.get("serial", ""),
                "pin": pin,
                "time": ts.isoformat(),
                "status": getattr(a, "status", None),
                "punch": getattr(a, "punch", None),
            })
            if newest is None or ts > newest:
                newest = ts

        if rows:
            stamp = datetime.now().strftime("%Y%m%d%H%M%S%f")
            path = os.path.join(outbox, f"punches_{device_id}_{stamp}.jsonl")
            write_lines_atomic(path, rows)
            log("PUNCH", f"{name}: {len(rows)} punches handed to the app")
        # Only now that the file is on disk does the mark move.
        if newest is not None:
            marks[device_id] = newest.isoformat()

        status["newPunches"] = len(rows)
        status["ok"] = True
        status["lastContact"] = datetime.now().isoformat()
        log("OK", f"{name}: {len(records)} on device, {len(rows)} new")
    except Exception as e:  # noqa: BLE001 - one bad device never stops the others
        status["error"] = str(e) or e.__class__.__name__
        log("ERROR", f"{name} ({ip}): {status['error']}")
    finally:
        if conn:
            if disabled:
                safe_call(conn.enable_device)
            safe_call(conn.disconnect)
    return status


# ── main loop ────────────────────────────────────────────────────────────────

def run(args):
    state_dir = args.state or default_state_dir()
    outbox = args.outbox or os.path.join(state_dir, "outbox")
    devices_path = args.devices or os.path.join(state_dir, "devices.json")
    os.makedirs(state_dir, exist_ok=True)
    os.makedirs(outbox, exist_ok=True)
    marks_path = os.path.join(state_dir, "read_marks.json")
    status_path = os.path.join(state_dir, "status.json")

    log("ENGINE", f"GMWF biometric reader v{ENGINE_VERSION}")
    log("ENGINE", f"Device list: {devices_path}")
    if ZK is None:
        log("ERROR", "pyzk is not installed. Use 'Install packages' in the app.")

    while True:
        cfg = read_json(devices_path, {})
        devices = [d for d in cfg.get("devices", []) if d.get("enabled", True)]
        interval = max(30, int(cfg.get("interval_seconds") or 120))
        marks = read_json(marks_path, {})

        if not devices:
            log("IDLE", "No devices assigned to this PC.")
        statuses = []
        for dev in devices:
            statuses.append(read_device(dev, cfg, outbox, marks))
            write_json_atomic(marks_path, marks)

        write_json_atomic(status_path, {
            "engineVersion": ENGINE_VERSION,
            "pid": os.getpid(),
            "updatedAt": datetime.now().isoformat(),
            "intervalSeconds": interval,
            "pyzk": ZK is not None,
            "devices": statuses,
        })

        if args.once:
            return 0
        # Sleep in short steps so "Read now" (the app touches read_now.flag) is quick.
        flag = os.path.join(state_dir, "read_now.flag")
        waited = 0
        while waited < interval:
            if os.path.exists(flag):
                safe_call(lambda: os.remove(flag))
                break
            time.sleep(2)
            waited += 2


def main():
    ap = argparse.ArgumentParser(description="GMWF biometric reader (ZKTeco pull mode)")
    ap.add_argument("--devices")
    ap.add_argument("--outbox")
    ap.add_argument("--state")
    ap.add_argument("--once", action="store_true")
    ap.add_argument("--probe")
    ap.add_argument("--port", type=int, default=4370)
    ap.add_argument("--password", type=int, default=0)
    ap.add_argument("--timeout", type=int, default=6)
    ap.add_argument("--config", help="ignored (old engine option)")
    args = ap.parse_args()

    if args.probe:
        return probe(args.probe, args.port, args.password, args.timeout)
    try:
        return run(args)
    except KeyboardInterrupt:
        log("ENGINE", "Stopped.")
        return 0
    except Exception:  # noqa: BLE001
        traceback.print_exc()
        return 1


if __name__ == "__main__":
    sys.exit(main())
