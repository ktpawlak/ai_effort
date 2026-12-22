import ctypes, socket, struct, os, sys
libc = ctypes.CDLL(None, use_errno=True)
prof, peer = sys.argv[1], sys.argv[2]
s = socket.socket(10, socket.SOCK_DGRAM); s.connect((peer, 443))
b = ctypes.create_string_buffer(struct.pack("=H", 0) + b"\0"*14, 16)
msg = "  [%s peer=%s] AF_UNSPEC disconnect = " % (prof, s.getpeername()[0])
with open("/proc/self/attr/apparmor/current", "w") as f: f.write("changeprofile " + prof)
r = libc.connect(s.fileno(), b, 16); e = ctypes.get_errno()
os.write(1, (msg + ("0" if r == 0 else f"{r} ({os.strerror(e)})") + "\n").encode())
