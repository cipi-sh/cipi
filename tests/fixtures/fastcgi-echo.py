#!/usr/bin/env python3
"""A PHP-FPM that runs nothing: it answers each request with what nginx asked
it to run. For the tests that start a real nginx on a vhost of Cipi's.

    fastcgi-echo.py <socket> [<root to leave out of the file's name>]

The answer: "<file> <REQUEST_URI>", and a Cache-Control nginx may keep.
"""
import os
import socket
import struct
import sys

path, root = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else "")
if os.path.exists(path):
    os.unlink(path)
server = socket.socket(socket.AF_UNIX)
server.bind(path)
os.chmod(path, 0o666)
server.listen(16)


def exact(conn, n):
    data = b""
    while len(data) < n:
        part = conn.recv(n - len(data))
        if not part:
            raise EOFError
        data += part
    return data


def length(data, i):
    if data[i] < 128:
        return data[i], i + 1
    return struct.unpack(">I", data[i:i + 4])[0] & 0x7FFFFFFF, i + 4


while True:
    conn, _ = server.accept()
    try:
        params, rid = b"", 1
        while True:
            _, kind, rid, size, pad, _ = struct.unpack(">BBHHBB", exact(conn, 8))
            body = exact(conn, size)
            exact(conn, pad)
            if kind == 4:
                params += body
            if kind == 5 and size == 0:
                break
        env, i = {}, 0
        while i < len(params):
            n, i = length(params, i)
            v, i = length(params, i)
            env[params[i:i + n].decode()] = params[i + n:i + n + v].decode("utf-8", "replace")
            i += n + v
        name = os.path.realpath(env.get("SCRIPT_FILENAME", ""))
        if root and name.startswith(os.path.realpath(root)):
            name = name[len(os.path.realpath(root)):]
        out = ("Content-Type: text/plain\r\n\r\n%s %s\n" % (name, env.get("REQUEST_URI", ""))).encode()
        conn.sendall(struct.pack(">BBHHBB", 1, 6, rid, len(out), 0, 0) + out)
        conn.sendall(struct.pack(">BBHHBB", 1, 6, rid, 0, 0, 0))
        conn.sendall(struct.pack(">BBHHBBIB3x", 1, 3, rid, 8, 0, 0, 0, 0))
    except (EOFError, OSError):
        pass
    finally:
        conn.close()
