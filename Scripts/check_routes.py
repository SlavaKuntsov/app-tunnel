"""Temporarily prefer en0 for IPv4 and verify the Urban VPN SOCKS path."""
import concurrent.futures
import re
import subprocess as sp
import sys
import time

from check_telegram import ROOT, proxy, trace, urban

ROUTES = ROOT / "Scripts/routes.sh"


def prefixes():
    table = sp.check_output(["/usr/sbin/netstat", "-rn", "-f", "inet"], text=True)
    return [fields[3] for row in table.splitlines()
            if len(fields := row.split()) >= 4 and fields[0].endswith("/1")]


def compare(port):
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        return tuple(pool.map(trace, [None, port]))


def simulate():
    order = ["vpn 0.0.0.0/1", "vpn 128.0.0.0/1", "direct 0.0.0.0/1", "direct 128.0.0.0/1"]
    for mode, code, owned in [("simulate", 0, order), ("simulate-failure", 5, order[:-1])]:
        changes = ["add " + name for name in order] + ["delete " + name for name in reversed(owned)]
        result = sp.run(["/bin/sh", ROUTES, mode], text=True, capture_output=True)
        if result.returncode != code or result.stdout.splitlines() != changes + ["restored"]:
            raise RuntimeError("Проверка отката не пройдена. Проверьте en0, VPN и маршруты /1.")
    print("Откат после четырёх добавлений и после частичного сбоя проверен.", flush=True)


def routes(vpn):
    for scope in [[], ["-ifscope", vpn]]:
        info = sp.run(["/sbin/route", "-n", "get", *scope, "1.1.1.1"],
                      capture_output=True, text=True)
        nic = re.search(r"interface: (\w+)", info.stdout)
        print("Маршрут", scope or "по умолчанию", nic[1] if nic else "не найден", flush=True)


def live(check=None):
    vpn = urban()
    sp.run(["swift", "build"], cwd=ROOT, check=True)
    with proxy(vpn) as tunnel, proxy("en0") as direct:
        initial, via_vpn = compare(tunnel)
        physical = trace(direct)
        if initial != via_vpn or initial == physical or prefixes():
            raise RuntimeError("Исходные маршруты не подходят для теста")
        # Pass the fixed helper by value so the authorization does not cover a mutable file path.
        auth = '''on run argv
            do shell script ("/bin/sh -c " & quoted form of (item 1 of argv) & " routes live") with administrator privileges
        end run'''
        print("Ожидаю подтверждения macOS. После подтверждения тест займёт 30 секунд.", flush=True)
        tested = False
        with sp.Popen(["/usr/bin/osascript", "-e", auth, ROUTES.read_text()], stdout=sp.DEVNULL) as job:
            try:
                while job.poll() is None:
                    if prefixes().count("en0") == 2:
                        print("Временные маршруты активны.", flush=True)
                        time.sleep(1)
                        routes(vpn)
                        current = trace(None)
                        print("Прямой IP совпал:", current == physical, flush=True)
                        try:
                            proxied = trace(tunnel)
                        except sp.CalledProcessError:
                            time.sleep(2)
                            proxied = trace(tunnel)
                        tested = current == physical and proxied == via_vpn and urban() == vpn
                        print("Прямой выход и VPN разделены." if tested else "Разделение не подтверждено.", flush=True)
                        if tested and check is not None:
                            check(vpn)
                            if prefixes().count("en0") != 2 or trace(None) != physical:
                                raise RuntimeError("Маршрут сменился во время проверки")
                        break
                    time.sleep(0.3)
            finally:
                status = job.wait()
                if prefixes() or urban() != vpn or trace(None) != initial:
                    raise RuntimeError("Возврат исходного маршрута не подтверждён")
                print("Исходный IPv4 и маршрут Urban VPN подтверждены.")
        if status or not tested:
            raise SystemExit(1)


if __name__ == "__main__":
    simulate()
    routes(urban())
    if sys.argv[1:] == ["--live"]:
        live()
