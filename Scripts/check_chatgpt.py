"""Run a separate desktop app profile and count connections without recording endpoints."""
import argparse
import contextlib
import csv
import os
import subprocess as sp
import tempfile
import time
from pathlib import Path

from check_routes import live, simulate
from check_telegram import ROOT, proxy, urban

CLIENTS = {"ChatGPT": "Codex (Aperitif)", "OpenCode": "OpenCode Helper"}


def descendants(pid):
    tree = sp.check_output(["/bin/ps", "-axo", "pid=,ppid="], text=True)
    pairs = [tuple(map(int, row.split())) for row in tree.splitlines()]
    result = {pid}
    while True:
        children = {child for child, parent in pairs if parent in result}
        if children <= result:
            return result
        result.update(children)


@contextlib.contextmanager
def isolated(port, app):
    with tempfile.TemporaryDirectory(dir=ROOT / ".build") as root:
        profile = Path(root) / "profile"
        env = {k: os.environ[k] for k in ("PATH", "USER", "LANG", "TMPDIR") if k in os.environ}
        env.update(HOME=root, CFFIXED_USER_HOME=root, CODEX_HOME=root + "/.codex",
                   HTTPS_PROXY=f"http://127.0.0.1:{port}",
                   ALL_PROXY=f"socks5h://127.0.0.1:{port}", NO_PROXY="localhost,127.0.0.1,::1")
        args = [f"/Applications/{app}.app/Contents/MacOS/{app}", f"--user-data-dir={profile}", f"--proxy-server=socks5://127.0.0.1:{port}",
                "--disable-quic", "--no-first-run"]
        with sp.Popen(args, env=env, stdout=sp.DEVNULL, stderr=sp.DEVNULL) as child:
            try:
                yield child
            finally:
                if child.poll() is None:
                    child.terminate()
                    child.wait(timeout=10)


def observe(child, port):
    if child.poll() is not None:
        raise RuntimeError("Отдельный процесс приложения завершился")
    pids = ",".join(map(str, descendants(child.pid)))
    result = sp.run(["/usr/sbin/lsof", "-nP", "-a", "-p", pids, "-iTCP", "-sTCP:ESTABLISHED", "-Fpcn"],
                    capture_output=True, text=True)
    if result.returncode not in (0, 1) or result.stderr:
        raise RuntimeError("Не удалось проверить сокеты")
    proxied, outside = set(), set()
    for line in result.stdout.splitlines():
        if line.startswith("p"):
            pid = line[1:]
        elif line.startswith("c"):
            command = line[1:]
        elif line.startswith("n") and "->" in line:
            remote = line.split("->")[1]
            if remote == f"127.0.0.1:{port}":
                proxied.add((pid, command))
            elif not remote.startswith(("127.", "[::1]:")):
                outside.add((pid, command))
    return proxied, outside


def check(vpn, app):
    with proxy(vpn, "chat") as port, isolated(port, app) as child:
        owner = sp.check_output(["/usr/sbin/lsof", "-nP", "-t", f"-iTCP:{port}", "-sTCP:LISTEN"],
                                text=True).strip()
        if not owner.isdigit():
            raise RuntimeError("Не удалось определить процесс прокси")
        seen, external = set(), set()
        for _ in range(16):
            time.sleep(0.45)
            local, outside = observe(child, port)
            seen.update(name for _, name in local)
            external.update(name for _, name in outside)
        stats = sp.check_output(["/usr/bin/nettop", "-n", "-m", "tcp", "-L", "1",
                                 "-p", owner, "-J", "interface,bytes_in,bytes_out"], text=True, timeout=4)
        rows = [r for r in csv.reader(stats.splitlines()) if len(r) >= 4 and r[1] and r[2].isdigit()]
        print("Клиенты прокси:", sorted(seen), flush=True)
        print("Внешние TCP в обход прокси:", sorted(external), flush=True)
        print("Интерфейсы прокси:", sorted({r[1] for r in rows}), flush=True)
        if external or CLIENTS[app] not in seen:
            raise RuntimeError(f"Не подтверждена привязка {app} к прокси")
        if any(r[1] not in ("lo0", vpn) for r in rows) or not any(
                r[1] == vpn and int(r[2]) > 0 and int(r[3]) > 0 for r in rows):
            raise RuntimeError("Не подтверждён обмен через VPN")
        print(f"{app} → прокси → {vpn}, подтверждён двусторонний TCP.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--live", action="store_true", help="На 30 секунд изменить маршруты IPv4")
    parser.add_argument("--app", choices=CLIENTS, default="ChatGPT")
    args = parser.parse_args()
    if args.live:
        simulate()
        live(lambda vpn: check(vpn, args.app))
    else:
        sp.run(["swift", "build"], cwd=ROOT, check=True)
        check(urban(), args.app)
