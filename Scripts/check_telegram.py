"""Isolated macOS smoke test. Never changes the system route or the user's Telegram profile."""
import concurrent.futures
import contextlib
import csv
import ipaddress
from pathlib import Path
import re
import socket
import subprocess as sp
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
APP = "/Applications/Telegram.app/Contents/MacOS/Telegram"
PROBE = ROOT / ".build/debug/AppTunnelProbe"


def urban():
    status = sp.check_output(["/usr/sbin/scutil", "--nc", "status", "Urban VPN Desktop"], text=True)
    match = re.search(r"InterfaceName\s*:\s*(utun\d+)\b", status)
    if not status.startswith("Connected\n") or not match:
        raise RuntimeError("Urban VPN Desktop не подключён")
    return match[1]


@contextlib.contextmanager
def running(*args):
    with sp.Popen(args, stdout=sp.DEVNULL, stderr=sp.DEVNULL) as process:
        try:
            yield process
        finally:
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=10)


@contextlib.contextmanager
def proxy(interface, mode="socks"):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    with running(PROBE, mode, interface, str(port)) as child:
        for _ in range(40):
            if child.poll() is not None:
                break
            result = sp.run(["/usr/sbin/lsof", "-nP", "-a", "-p", str(child.pid),
                             "-iTCP", "-sTCP:LISTEN", "-Fn"], capture_output=True, text=True)
            if f"n127.0.0.1:{port}" in result.stdout.splitlines():
                yield port
                return
            time.sleep(0.1)
        raise RuntimeError(f"Не удалось запустить прокси на {interface}")


def trace(port):
    proxy_url = f"socks5h://127.0.0.1:{port}" if port else ""
    output = sp.check_output(["/usr/bin/curl", "-q", "-fsS", "--max-time", "12",
                              "--noproxy", "", "--proxy", proxy_url, "https://1.1.1.1/cdn-cgi/trace"],
                             text=True, timeout=15)
    for line in output.splitlines():
        if line.startswith("ip="):
            return ipaddress.IPv4Address(line[3:])
    raise RuntimeError("В ответе Cloudflare нет IP")


def traffic(child, vpn):
    for _ in range(15):
        if child.poll() is not None:
            raise RuntimeError("Тестовый Telegram завершился")
        stats = sp.check_output(["/usr/bin/nettop", "-n", "-m", "tcp", "-L", "1", "-p",
                                 str(child.pid), "-J", "interface,bytes_in,bytes_out"], text=True, timeout=5)
        rows = [r for r in csv.reader(stats.splitlines()) if len(r) >= 4 and r[1] and r[2].isdigit()]
        if rows and any(r[1] != vpn for r in rows):
            raise RuntimeError("У тестового Telegram обнаружен другой TCP-маршрут")
        if any(int(r[2]) and int(r[3]) for r in rows):
            return
        time.sleep(0.5)
    raise RuntimeError("Не обнаружен обмен данными Telegram")


def check_protocol(port):
    for request, expected in [(b"\x05\x01\x02", b"\x05\xff"),
                              (b"\x05\x01\x00\x05\x03\x00\x01", b"\x05\x00\x05\x07"),
                              (b"\x05\x01\x00\x05\x01\x00\x04", b"\x05\x00\x05\x08")]:
        with socket.create_connection(("127.0.0.1", port), timeout=3) as client:
            client.sendall(request)
            if client.makefile("rb").read(len(expected)) != expected:
                raise RuntimeError("Некорректный ответ SOCKS5")


def main():
    vpn = urban()
    sp.run(["swift", "build"], cwd=ROOT, check=True)
    with proxy(vpn) as tunnel, proxy("en0") as direct:
        check_protocol(tunnel)
        with tempfile.TemporaryDirectory(dir=ROOT / ".build") as profile:
            print("Изолированный Telegram. Входить в аккаунт не нужно.", flush=True)
            with running(APP, "-noupdate", "-workdir", profile) as telegram:
                traffic(telegram, vpn)
                with concurrent.futures.ThreadPoolExecutor(3) as pool:
                    default, via_vpn, via_direct = pool.map(trace, [None, tunnel, direct])
                traffic(telegram, vpn)
                if urban() != vpn or default != via_vpn or via_direct == via_vpn:
                    raise RuntimeError("Маршруты не подтверждены")
                print(f"Telegram TCP → {vpn}. SOCKS5 → {vpn} совпал с системным выходом.")
                print("curl → SOCKS5 → en0. Внешний IPv4 отличается от VPN.")


if __name__ == "__main__":
    main()
