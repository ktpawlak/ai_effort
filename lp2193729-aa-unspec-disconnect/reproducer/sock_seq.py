import ctypes, socket, struct, os, sys
libc = ctypes.CDLL(None, use_errno=True)
def sa6(a, p): return struct.pack("=H", 10) + struct.pack("!HI16sI", p, 0, socket.inet_pton(10, a), 0)
def sa4(a, p): return struct.pack("=H", 2) + struct.pack("!H4s8x", p, socket.inet_aton(a))
def unspec(): return struct.pack("=H", 0) + b"\0"*14
def conn(fd, sa, label):
    b = ctypes.create_string_buffer(sa, len(sa)); r = libc.connect(fd, b, len(sa)); e = ctypes.get_errno()
    nb = ctypes.create_string_buffer(28); nl = ctypes.c_uint32(28); libc.getsockname(fd, nb, ctypes.byref(nl))
    fam = struct.unpack("=H", nb.raw[:2])[0]; port = struct.unpack("!H", nb.raw[2:4])[0]
    local = socket.inet_ntop(10, nb.raw[8:24]) if fam == 10 else str(fam)
    res = "0" if r == 0 else f"{r} ({os.strerror(e)})"
    print(f"  connect({label:30}) = {res:28} local={local}:{port}")
v4 = sys.argv[1] if len(sys.argv) > 1 else "8.8.8.8"
s = socket.socket(10, socket.SOCK_DGRAM); fd = s.fileno()
conn(fd, sa6("2a04:4e42::347", 443), "AF_INET6 2a04:4e42::347")
conn(fd, unspec(), "AF_UNSPEC (disconnect)")
conn(fd, sa6("2a04:4e42:400::347", 443), "AF_INET6 2a04:4e42:400::347")
conn(fd, unspec(), "AF_UNSPEC (disconnect)")
conn(fd, sa6("::ffff:" + v4, 443), "AF_INET6 ::ffff:" + v4)
conn(fd, unspec(), "AF_UNSPEC (disconnect)")
conn(fd, sa4(v4, 443), "AF_INET " + v4 + " on v6 sock")
