#!/usr/bin/env python3
# henge-iphone.py 1.2.0 (2026-12-28 17:15 America/Mazatlan)
#
# Runs inside macOS on a Henge virtual Mac. The virtual Mac has no USB port the iPhone can reach (iPadOS gives no
# app access to a connected iPhone), but its user-mode network can open TCP connections to the iPad's local
# network. This is a small usbmuxd: it answers the usbmuxd protocol (the one Xcode, iloader, libimobiledevice and
# idevice use) and shows one iPhone, "connected" over Wi-Fi, whose lockdown port it reaches at the iPhone's IP with
# a pairing file you already have (StikDebug, SideStore, iloader or jitterbugpair).
#
# Setup, in ~/Henge/iPhone/ (the shared folder: on the iPad it is Files > Henge > Shared > iPhone):
#   - the pairing file (*.plist, *.mobiledevicepairing or *.mobiledevicepair)
#   - ip.txt with the iPhone's Wi-Fi address (iPhone: Settings > Wi-Fi > (i) > IP Address)
# Then: sudo python3 ~/Henge/iPhone/henge-iphone.py --takeover
# --takeover moves macOS's /var/run/usbmuxd aside while this runs (any app then sees the iPhone) and puts it back
# when it stops (Control-C). Without it, it listens on /tmp/henge-usbmuxd; start the client with
#   USBMUXD_SOCKET_ADDRESS=unix:/tmp/henge-usbmuxd <program>
#
# Changelog
# 1.2.0 (2026-12-28 17:15): iloader got the record and then "device does not have pairing file" (lockdown's
#        InvalidHostID: the iPhone doesn't know that pairing). --check now asks the iPhone itself (lockdown
#        StartSession with each pairing file's HostID) and says which file it accepts; with several pairing files
#        in the folder, the one the iPhone accepts is the one sent.
# 1.1.0 (2026-12-28 17:10): iloader said "device does not have pairing file": the pairing record now always goes
#        out for our iPhone (UDID compared without case, no UDID asked is fine), it is completed with the keys
#        idevice requires (WiFiMACAddress, SystemBUID, HostID; text certificates become data), every request is
#        shown in the window, and --check lists the keys the pairing file is missing. The iPhone is now shown as a
#        USB device (apps then ask this usbmuxd for the pairing record and tunnel through it, as with a cable);
#        --as-network shows it as a Wi-Fi device like 1.0.0.
# 1.0.0 (2026-12-28 16:40): first version: ListDevices, Listen, Connect, ReadPairRecord, ReadBUID, SavePairRecord,
#        DeletePairRecord, ListListeners; Network device with a macOS sockaddr NetworkAddress; check command.
#        Needs proper testing with a real iPhone.

import argparse
import glob
import os
import plistlib
import select
import signal
import socket
import struct
import sys
import threading
import time

VERSION = "1.2.0"
SYSTEM_SOCKET = "/var/run/usbmuxd"
MOVED_SOCKET = "/var/run/usbmuxd.henge-original"
DEFAULT_SOCKET = "/tmp/henge-usbmuxd"
LOCKDOWN_PORT = 62078
DEVICE_ID = 1
PAIR_EXTS = (".plist", ".mobiledevicepairing", ".mobiledevicepair")

ARGS = None
LOCK = threading.Lock()


def log(msg):
    sys.stderr.write(time.strftime("%H:%M:%S ") + msg + "\n")
    sys.stderr.flush()


def folder():
    if ARGS.folder:
        return os.path.expanduser(ARGS.folder)
    # under sudo, ~ is root's home: use the user who ran sudo
    user = os.environ.get("SUDO_USER")
    home = os.path.expanduser("~" + user) if user else os.path.expanduser("~")
    return os.path.join(home, "Henge", "iPhone")


ACCEPTED = {}


def lockdown_try(ip, rec):
    """Asks the iPhone's lockdown to start a session with this record's HostID. Returns (ok, detail)."""
    s = socket.create_connection((ip, LOCKDOWN_PORT), timeout=8)
    try:
        def ask(obj):
            body = plistlib.dumps(obj, fmt=plistlib.FMT_XML)
            s.sendall(struct.pack(">I", len(body)) + body)
            n = struct.unpack(">I", recv_exact(s, 4))[0]
            return plistlib.loads(recv_exact(s, n))
        ask({"Label": "henge-iphone", "Request": "QueryType"})
        r = ask({"Label": "henge-iphone", "Request": "StartSession",
                 "HostID": rec.get("HostID", ""), "SystemBUID": rec.get("SystemBUID", "")})
        if r.get("Error"):
            return False, str(r.get("Error"))
        return True, "SSL" if r.get("EnableSessionSSL") else "ok"
    finally:
        s.close()


def candidate_files():
    if ARGS.pair:
        return [os.path.expanduser(ARGS.pair)]
    out = []
    for p in sorted(glob.glob(os.path.join(folder(), "*"))):
        if p.lower().endswith(PAIR_EXTS) and not os.path.basename(p).startswith("."):
            out.append(p)
    return out


def load_pairing():
    """Returns (udid, record dict, raw bytes) or raises with a readable message."""
    paths = []
    paths = candidate_files()
    # the file the iPhone accepted goes first
    good = [p for p in paths if ACCEPTED.get(p)]
    paths = good + [p for p in paths if p not in good]
    if not paths:
        raise RuntimeError("no pairing file in %s (put StikDebug's or SideStore's pairing file there)" % folder())
    errors = []
    for p in paths:
        try:
            with open(p, "rb") as f:
                raw = f.read()
            rec = plistlib.loads(raw)
            if not isinstance(rec, dict) or "HostPrivateKey" not in rec or "HostCertificate" not in rec:
                errors.append("%s: not a pairing file" % os.path.basename(p))
                continue
            udid = ARGS.udid or rec.get("UDID") or rec.get("udid") or ""
            if not udid:
                udid_file = os.path.join(folder(), "udid.txt")
                if os.path.exists(udid_file):
                    udid = open(udid_file).read().strip()
            if not udid:
                errors.append("%s: has no UDID; add udid.txt with the iPhone's UDID" % os.path.basename(p))
                continue
            out = normalize(rec, udid)
            return udid, out, plistlib.dumps(out, fmt=plistlib.FMT_XML)
        except Exception as e:
            errors.append("%s: %s" % (os.path.basename(p), e))
    raise RuntimeError("; ".join(errors))


DATA_KEYS = ("DeviceCertificate", "HostCertificate", "HostPrivateKey", "RootCertificate", "RootPrivateKey")
REQUIRED = DATA_KEYS + ("SystemBUID", "HostID", "WiFiMACAddress")


def missing_keys(rec):
    return [k for k in REQUIRED if k not in rec]


def normalize(rec, udid):
    """The record idevice (iloader) and libimobiledevice accept: certificates and keys as data, the strings they
    require present. Lockdown checks only the certificates, so placeholders are fine for the rest."""
    out = dict(rec)
    for k in DATA_KEYS:
        v = out.get(k)
        if isinstance(v, str):
            out[k] = v.encode("utf-8")
    if not out.get("WiFiMACAddress"):
        out["WiFiMACAddress"] = "00:00:00:00:00:00"
    if not out.get("SystemBUID"):
        out["SystemBUID"] = out.get("HostID", "00000000-0000-0000-0000-000000000000")
    if not out.get("HostID"):
        out["HostID"] = out["SystemBUID"]
    out["UDID"] = udid
    return out


def load_ip():
    if ARGS.ip:
        return ARGS.ip.strip()
    p = os.path.join(folder(), "ip.txt")
    if not os.path.exists(p):
        raise RuntimeError("no ip.txt in %s (iPhone: Settings > Wi-Fi > (i) > IP Address)" % folder())
    ip = open(p).read().strip().split()[0]
    socket.inet_aton(ip)
    return ip


def network_address(ip):
    # macOS struct sockaddr_in: sa_len 16, AF_INET 2, port 0, address, zero padding
    return bytes([16, 2, 0, 0]) + socket.inet_aton(ip) + bytes(8)


def device_entry():
    udid, _, _ = load_pairing()
    ip = load_ip()
    if ARGS.as_network:
        props = {
            "ConnectionType": "Network",
            "DeviceID": DEVICE_ID,
            "EscapedFullServiceName": "henge-wifi@" + udid,
            "InterfaceIndex": 0,
            "NetworkAddress": network_address(ip),
            "SerialNumber": udid,
        }
    else:
        # looks like a cable: every connection goes through Connect, which reaches the iPhone over Wi-Fi
        props = {
            "ConnectionSpeed": 480000000,
            "ConnectionType": "USB",
            "DeviceID": DEVICE_ID,
            "LocationID": 0x01100000,
            "ProductID": 0x12A8,
            "SerialNumber": udid,
            "USBSerialNumber": udid.replace("-", ""),
        }
    return {"DeviceID": DEVICE_ID, "MessageType": "Attached", "Properties": props}


def send_plist(conn, tag, obj):
    body = plistlib.dumps(obj, fmt=plistlib.FMT_XML)
    conn.sendall(struct.pack("<IIII", 16 + len(body), 1, 8, tag) + body)


def recv_exact(conn, n):
    buf = b""
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            return None
        buf += chunk
    return buf


def result(conn, tag, number):
    send_plist(conn, tag, {"MessageType": "Result", "Number": number})


def relay(a, b):
    socks = [a, b]
    try:
        while True:
            r, _, x = select.select(socks, [], socks, 300)
            if x:
                break
            if not r:
                continue
            for s in r:
                data = s.recv(65536)
                if not data:
                    return
                (b if s is a else a).sendall(data)
    except OSError:
        pass
    finally:
        for s in socks:
            try:
                s.close()
            except OSError:
                pass


def handle(conn):
    try:
        while True:
            hdr = recv_exact(conn, 16)
            if hdr is None:
                return
            length, version, mtype, tag = struct.unpack("<IIII", hdr)
            body = recv_exact(conn, length - 16) if length > 16 else b""
            if body is None:
                return
            if mtype != 8:
                log("unsupported message type %d (binary protocol)" % mtype)
                result(conn, tag, 1)
                continue
            msg = plistlib.loads(body)
            kind = msg.get("MessageType", "")
            log("<- %s%s" % (kind, (" " + str(msg.get("PairRecordID"))) if "PairRecordID" in msg else ""))
            if kind == "ListDevices":
                try:
                    send_plist(conn, tag, {"DeviceList": [device_entry()]})
                except Exception as e:
                    log("no device: %s" % e)
                    send_plist(conn, tag, {"DeviceList": []})
            elif kind == "Listen":
                result(conn, tag, 0)
                try:
                    send_plist(conn, 0, device_entry())
                except Exception as e:
                    log("no device: %s" % e)
                # a listener keeps its connection open and only gets device events
                while conn.recv(4096):
                    pass
                return
            elif kind == "ListListeners":
                send_plist(conn, tag, {"ListenerList": []})
            elif kind == "ReadBUID":
                try:
                    _, rec, _ = load_pairing()
                    send_plist(conn, tag, {"BUID": rec.get("SystemBUID", "")})
                except Exception as e:
                    log("ReadBUID: %s" % e)
                    result(conn, tag, 2)
            elif kind == "ReadPairRecord":
                try:
                    udid, _, raw = load_pairing()
                    asked = str(msg.get("PairRecordID") or udid)
                    if asked.lower().replace("-", "") != udid.lower().replace("-", ""):
                        log("ReadPairRecord for %s, but the pairing file is for %s: sending it anyway" % (asked, udid))
                    send_plist(conn, tag, {"PairRecordData": raw})
                    log("-> pairing record sent (%d bytes)" % len(raw))
                except Exception as e:
                    log("ReadPairRecord: %s" % e)
                    result(conn, tag, 2)
            elif kind in ("SavePairRecord", "DeletePairRecord"):
                # the pairing file in the folder is the one record; a new pairing is saved next to it
                if kind == "SavePairRecord" and msg.get("PairRecordData"):
                    name = "nuevo-%s.plist" % time.strftime("%Y%m%d-%H%M%S")
                    try:
                        with open(os.path.join(folder(), name), "wb") as f:
                            f.write(msg["PairRecordData"])
                        log("saved a new pairing record as %s" % name)
                    except OSError as e:
                        log("SavePairRecord: %s" % e)
                result(conn, tag, 0)
            elif kind == "Connect":
                p = int(msg.get("PortNumber", 0))
                port = ((p & 0xFF) << 8) | ((p >> 8) & 0xFF)  # sent in network byte order
                try:
                    ip = load_ip()
                    dev = socket.create_connection((ip, port), timeout=10)
                    dev.settimeout(None)
                    dev.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                except Exception as e:
                    log("Connect %s:%d failed: %s" % (ARGS.ip or "iPhone", port, e))
                    result(conn, tag, 3)  # connection refused
                    continue
                log("connected to the iPhone, port %d" % port)
                result(conn, tag, 0)
                relay(conn, dev)
                return
            else:
                log("unknown request %s" % kind)
                result(conn, tag, 1)
    except Exception as e:
        log("client error: %s" % e)
    finally:
        try:
            conn.close()
        except OSError:
            pass


def check_lockdown():
    """Tries each pairing file against the iPhone. Returns True when one is accepted."""
    try:
        ip = load_ip()
    except Exception as e:
        print("iPhone: %s" % e)
        return False
    any_ok = False
    for p in candidate_files():
        name = os.path.basename(p)
        try:
            rec = plistlib.loads(open(p, "rb").read())
        except Exception as e:
            print("  %s: unreadable (%s)" % (name, e))
            continue
        if not isinstance(rec, dict) or "HostID" not in rec:
            print("  %s: not a classic pairing file (no HostID)" % name)
            continue
        try:
            ok, detail = lockdown_try(ip, rec)
        except Exception as e:
            print("  %s: could not ask the iPhone (%s)" % (name, e))
            continue
        if ok:
            ACCEPTED[p] = True
            any_ok = True
            print("  %s: the iPhone ACCEPTS this pairing" % name)
        else:
            print("  %s: the iPhone REJECTS it (%s)" % (name, detail))
    if not any_ok:
        print("No pairing file is accepted by the iPhone. It forgot those pairings (iOS update, 'Trust'")
        print("reset, or the file is from another computer). Make a new one with iloader on a real Mac,")
        print("with the cable, once (Pairing / Manage pairing file), and put it in this folder.")
    return any_ok


def check():
    ok = True
    try:
        udid, rec, _ = load_pairing()
        print("Pairing file: OK (iPhone %s)" % udid)
        raw_rec = None
        for p in sorted(glob.glob(os.path.join(folder(), "*"))) if not ARGS.pair else [os.path.expanduser(ARGS.pair)]:
            if p.lower().endswith(PAIR_EXTS):
                try:
                    raw_rec = plistlib.loads(open(p, "rb").read())
                    break
                except Exception:
                    pass
        miss = missing_keys(raw_rec or {})
        if miss:
            print("  the file lacks %s (filled in when sent)" % ", ".join(miss))
        if not rec.get("WiFiMACAddress") and not rec.get("EnableWifiConnections", True):
            print("  note: this pairing file may not allow Wi-Fi")
    except Exception as e:
        ok = False
        print("Pairing file: %s" % e)
    try:
        ip = load_ip()
        s = socket.create_connection((ip, LOCKDOWN_PORT), timeout=8)
        s.close()
        print("iPhone at %s: lockdown port %d answers" % (ip, LOCKDOWN_PORT))
        print("Asking the iPhone which pairing file it knows:")
        if not check_lockdown():
            ok = False
    except Exception as e:
        ok = False
        print("iPhone: can't reach port %d: %s (same Wi-Fi as the iPad? iPhone unlocked?)" % (LOCKDOWN_PORT, e))
    return 0 if ok else 1


def serve(path):
    if os.path.exists(path):
        os.unlink(path)
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(path)
    os.chmod(path, 0o777)
    srv.listen(32)
    log("henge-iphone %s listening on %s" % (VERSION, path))
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()


def main():
    global ARGS
    ap = argparse.ArgumentParser(description="usbmuxd for an iPhone over Wi-Fi, inside a Henge Mac")
    ap.add_argument("--takeover", action="store_true", help="serve on /var/run/usbmuxd (needs sudo)")
    ap.add_argument("--socket", default=None, help="socket path (default /tmp/henge-usbmuxd)")
    ap.add_argument("--folder", default=None, help="folder with the pairing file and ip.txt (default ~/Henge/iPhone)")
    ap.add_argument("--pair", default=None, help="pairing file")
    ap.add_argument("--ip", default=None, help="iPhone Wi-Fi address")
    ap.add_argument("--udid", default=None, help="iPhone UDID, if the pairing file has none")
    ap.add_argument("--as-network", action="store_true", help="show the iPhone as a Wi-Fi device, not as USB")
    ap.add_argument("--check", action="store_true", help="check the pairing file and that the iPhone answers")
    ap.add_argument("-v", "--verbose", action="store_true")
    ARGS = ap.parse_args()

    if ARGS.check:
        sys.exit(check())

    try:
        check_lockdown()
    except Exception as e:
        log("pairing test skipped: %s" % e)

    if not ARGS.takeover:
        serve(ARGS.socket or DEFAULT_SOCKET)
        return

    if os.geteuid() != 0:
        sys.exit("--takeover needs sudo")
    moved = False
    if os.path.exists(SYSTEM_SOCKET) and not os.path.exists(MOVED_SOCKET):
        os.rename(SYSTEM_SOCKET, MOVED_SOCKET)
        moved = True
        log("moved macOS's usbmuxd socket aside")

    def restore(*_):
        try:
            if os.path.exists(SYSTEM_SOCKET):
                os.unlink(SYSTEM_SOCKET)
            if moved or os.path.exists(MOVED_SOCKET):
                os.rename(MOVED_SOCKET, SYSTEM_SOCKET)
                log("put macOS's usbmuxd socket back")
        finally:
            os._exit(0)

    signal.signal(signal.SIGINT, restore)
    signal.signal(signal.SIGTERM, restore)
    signal.signal(signal.SIGHUP, restore)
    try:
        serve(SYSTEM_SOCKET)
    finally:
        restore()


if __name__ == "__main__":
    main()
