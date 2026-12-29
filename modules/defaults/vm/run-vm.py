import argparse
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile


def main(vm, name, args):
    parser = argparse.ArgumentParser(prog=f"nix run .#vm-{name} --")
    parser.add_argument(
        "-p", "--publish", action="append", default=[], metavar="HOST:GUEST",
        help="forward TCP on 127.0.0.1 (repeatable)",
    )
    parser.add_argument(
        "-s", "--share", action="append", default=[], metavar="DIR:NAME[:rw]",
        help="mount DIR at /mnt/NAME (repeatable, read-only by default)",
    )
    parser.add_argument(
        "--network", action="store_true",
        help="allow outbound connections and use external Nix caches",
    )
    options = parser.parse_args(args)

    forwards = {}
    for value in options.publish:
        if not re.fullmatch(r"[0-9]{1,5}:[0-9]{1,5}", value):
            parser.error(f"expected HOST:GUEST, got {value!r}")
        host, guest = map(int, value.split(":"))
        if not (1 <= host <= 65535 and 1 <= guest <= 65535):
            parser.error("ports must be between 1 and 65535")
        if host in forwards:
            parser.error(f"duplicate host port {host}")
        forwards[host] = f"hostfwd=tcp:127.0.0.1:{host}-:{guest}"

    shares = {}
    for value in options.share:
        # Leave room for "vm-" in the 9p mount tag.
        match = re.fullmatch(
            r"([^:]+):([a-zA-Z0-9_-][a-zA-Z0-9_.-]{0,27})(:rw)?", value
        )
        if not match:
            parser.error(f"expected DIR:NAME[:rw], got {value!r}")
        source, tag, writable = match.groups()
        path = Path(source).resolve()
        if not path.is_dir():
            parser.error(f"no such directory: {path}")
        if tag in shares:
            parser.error(f"duplicate mount /mnt/{tag}")
        # QEMU uses doubled commas to escape separators in option values.
        source = str(path).replace(",", ",,")
        mode = "off" if writable else "on"
        shares[tag] = (
            f"local,path={source},security_model=none,"
            f"mount_tag=vm-{tag},readonly={mode}"
        )

    cache_home = os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache"
    cache = Path(cache_home) / "nixpedition"
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=f"{name}-", dir=cache) as tmp:
        network = ["restrict=off"] if options.network else []
        env = dict(
            os.environ,
            TMPDIR=tmp,
            USE_TMPDIR="1",
            NIX_DISK_IMAGE=f"{tmp}/root.qcow2",
            QEMU_NET_OPTS=",".join([*network, *forwards.values()]),
        )
        if options.network:
            params = env.get("QEMU_KERNEL_PARAMS", "")
            env["QEMU_KERNEL_PARAMS"] = f"{params} vm.network=1".strip()
        command = [vm]
        for share in shares.values():
            command.extend(["-virtfs", share])
        with subprocess.Popen(command, env=env) as guest:
            for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
                signal.signal(sig, lambda signum, _: guest.send_signal(signum))
            return guest.wait()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2], sys.argv[3:]))
