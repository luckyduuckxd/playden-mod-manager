#!/usr/bin/env python3
"""Local Paramiko SFTP test server for PlayDen Mod Manager integration tests.

Filesystem access is sandboxed under --root: remote absolute paths such as
/data/playden-games/3241660/... map to <root>/data/playden-games/3241660/...

Emulates the subset of an OpenSSH SFTP server the app uses (password + public
key auth, read/write, stat/lstat, mkdir/rmdir, chmod via setstat, rename and
the posix-rename extension). Test fixture only -- never expose this publicly.
"""

import argparse
import os
import posixpath
import socket
import stat
import sys
import threading
import time

import paramiko
from paramiko import SFTPAttributes, SFTPHandle, SFTPServer, SFTPServerInterface
from paramiko import SFTP_FAILURE, SFTP_NO_SUCH_FILE, SFTP_OK, SFTP_PERMISSION_DENIED


class Sandbox:
    def __init__(self, root):
        self.root = os.path.realpath(root)
        os.makedirs(self.root, exist_ok=True)

    def resolve(self, path):
        normalized = posixpath.normpath("/" + str(path).lstrip("/"))
        full = os.path.join(self.root, normalized.lstrip("/"))
        real = os.path.realpath(full)
        if real != self.root and not real.startswith(self.root + os.sep):
            raise PermissionError("path escapes sandbox")
        return full


class Handle(SFTPHandle):
    def __init__(self, fd, flags, sandbox, path):
        super().__init__(flags)
        self.sandbox = sandbox
        self.path = path
        if flags & os.O_WRONLY:
            self.writefile = os.fdopen(fd, "wb", 0)
        elif flags & os.O_RDWR:
            self.readfile = os.fdopen(fd, "r+b", 0)
            self.writefile = self.readfile
        else:
            self.readfile = os.fdopen(fd, "rb", 0)

    def stat(self):
        try:
            return SFTPAttributes.from_stat(os.stat(self.sandbox.resolve(self.path)))
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)


class StubSFTPServer(SFTPServerInterface):
    sandbox = None

    def _err(self, e):
        if isinstance(e, FileNotFoundError):
            return SFTP_NO_SUCH_FILE
        if isinstance(e, PermissionError):
            return SFTP_PERMISSION_DENIED
        return SFTPServer.convert_errno(e.errno) if isinstance(e, OSError) else SFTP_FAILURE

    def _attrs(self, st, filename=None):
        attrs = SFTPAttributes.from_stat(st, filename)
        attrs.st_mode = st.st_mode  # keep full mode including file type bits
        return attrs

    def list_folder(self, path):
        try:
            full = self.sandbox.resolve(path)
            result = []
            for name in os.listdir(full):
                st = os.lstat(os.path.join(full, name))
                result.append(self._attrs(st, name))
            return result
        except OSError as e:
            return self._err(e)

    def stat(self, path):
        try:
            return self._attrs(os.stat(self.sandbox.resolve(path)))
        except OSError as e:
            return self._err(e)

    def lstat(self, path):
        try:
            return self._attrs(os.lstat(self.sandbox.resolve(path)))
        except OSError as e:
            return self._err(e)

    def open(self, path, flags, attr):
        try:
            full = self.sandbox.resolve(path)
            mode = 0o644
            if attr is not None and getattr(attr, "st_mode", None) is not None:
                mode = stat.S_IMODE(attr.st_mode)
            fd = os.open(full, flags, mode)
            return Handle(fd, flags, self.sandbox, path)
        except OSError as e:
            return self._err(e)

    def remove(self, path):
        try:
            os.remove(self.sandbox.resolve(path))
            return SFTP_OK
        except OSError as e:
            return self._err(e)

    def rename(self, oldpath, newpath):
        try:
            target = self.sandbox.resolve(newpath)
            if os.path.exists(target):
                return SFTP_FAILURE
            os.rename(self.sandbox.resolve(oldpath), target)
            return SFTP_OK
        except OSError as e:
            return self._err(e)

    def posix_rename(self, oldpath, newpath):
        try:
            os.replace(self.sandbox.resolve(oldpath), self.sandbox.resolve(newpath))
            return SFTP_OK
        except OSError as e:
            return self._err(e)

    def mkdir(self, path, attr):
        try:
            full = self.sandbox.resolve(path)
            os.mkdir(full)
            if attr is not None and getattr(attr, "st_mode", None) is not None:
                os.chmod(full, stat.S_IMODE(attr.st_mode))
            else:
                os.chmod(full, 0o755)
            return SFTP_OK
        except OSError as e:
            return self._err(e)

    def rmdir(self, path):
        try:
            os.rmdir(self.sandbox.resolve(path))
            return SFTP_OK
        except OSError as e:
            return self._err(e)

    def chattr(self, path, attr):
        try:
            full = self.sandbox.resolve(path)
            if getattr(attr, "st_mode", None) is not None:
                os.chmod(full, stat.S_IMODE(attr.st_mode))
            if getattr(attr, "st_size", None) is not None:
                os.truncate(full, attr.st_size)
            return SFTP_OK
        except OSError as e:
            return self._err(e)

    def canonicalize(self, path):
        return posixpath.normpath("/" + str(path).lstrip("/"))

    def readlink(self, path):
        try:
            return os.readlink(self.sandbox.resolve(path))
        except OSError as e:
            return self._err(e)


class Server(paramiko.ServerInterface):
    def __init__(self, password, authorized_keys):
        self.password = password
        self.authorized_keys = authorized_keys

    def check_auth_password(self, username, password):
        if username == "root" and self.password is not None and password == self.password:
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_auth_publickey(self, username, key):
        if username == "root" and key.get_base64() in self.authorized_keys:
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def get_allowed_auths(self, username):
        return "publickey,password"

    def check_channel_request(self, kind, chanid):
        if kind == "session":
            return paramiko.OPEN_SUCCEEDED
        return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED


class SftpServerClass(StubSFTPServer):
    pass


def load_or_create_host_key(path):
    if os.path.exists(path):
        return paramiko.RSAKey(filename=path)
    key = paramiko.RSAKey.generate(2048)
    key.write_private_key_file(path)
    return key


def load_or_create_client_key(path):
    if os.path.exists(path):
        key = paramiko.RSAKey(filename=path)
    else:
        key = paramiko.RSAKey.generate(2048)
        key.write_private_key_file(path)
    return key


def serve_connection(conn, host_key, password, authorized_keys, sandbox):
    transport = None
    try:
        transport = paramiko.Transport(conn)
        transport.add_server_key(host_key)
        transport.set_subsystem_handler("sftp", SFTPServer, SftpServerClass)
        server = Server(password, authorized_keys)
        transport.start_server(server=server)
        while transport.is_active():
            chan = transport.accept(1)
            if chan is None:
                continue
            try:
                chan.settimeout(0.5)
                while chan.active:
                    time.sleep(0.05)
            except Exception:
                pass
            finally:
                try:
                    chan.close()
                except Exception:
                    pass
    except Exception as exc:  # pragma: no cover - fixture diagnostics
        print(f"connection error: {exc}", file=sys.stderr, flush=True)
    finally:
        try:
            if transport is not None:
                transport.close()
        except Exception:
            pass
        try:
            conn.close()
        except Exception:
            pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--host-key", required=True)
    parser.add_argument("--client-key-out", required=True)
    parser.add_argument("--password", default="test-password")
    parser.add_argument("--authorized-key-b64", default="")
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()

    sandbox = Sandbox(args.root)
    SftpServerClass.sandbox = sandbox

    host_key = load_or_create_host_key(args.host_key)
    client_key = load_or_create_client_key(args.client_key_out)
    authorized = {client_key.get_base64()}
    if args.authorized_key_b64:
        authorized.add(args.authorized_key_b64)

    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", args.port))
    sock.listen(16)
    port = sock.getsockname()[1]
    os.makedirs(sandbox.root, exist_ok=True)
    print(f"READY {port}", flush=True)

    try:
        while True:
            conn, _addr = sock.accept()
            thread = threading.Thread(
                target=serve_connection,
                args=(conn, host_key, args.password, authorized, sandbox),
                daemon=True,
            )
            thread.start()
    except KeyboardInterrupt:
        pass
    finally:
        sock.close()


if __name__ == "__main__":
    main()
