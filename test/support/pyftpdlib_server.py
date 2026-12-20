#!/usr/bin/env python3
"""Local pyftpdlib FTP server for PlayDen Mod Manager integration tests.

The server is chrooted to --root, so FTP paths such as
/data/playden-games/3241660 map to <root>/data/playden-games/3241660.
Supports anonymous login and one password user. Test fixture only.
"""

import argparse
import sys

from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler
from pyftpdlib.servers import FTPServer


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--passive-range", default=None, help="Optional inclusive port range, e.g. 30000-30009")
    parser.add_argument("--user", default="ps5")
    parser.add_argument("--password", default="secret")
    args = parser.parse_args()

    authorizer = DummyAuthorizer()
    perms = "elradfmwMT"
    authorizer.add_user(args.user, args.password, args.root, perm=perms)
    authorizer.add_anonymous(args.root, perm=perms)

    handler = FTPHandler
    handler.authorizer = authorizer
    handler.banner = "PlayDen test FTP ready"
    if args.passive_range:
        start, end = (int(part) for part in args.passive_range.split("-", 1))
        handler.passive_ports = range(start, end + 1)
    else:
        handler.passive_ports = None

    server = FTPServer((args.host, args.port), handler)
    port = server.socket.getsockname()[1]
    print(f"READY {port}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.close_all()


if __name__ == "__main__":
    sys.exit(main())
