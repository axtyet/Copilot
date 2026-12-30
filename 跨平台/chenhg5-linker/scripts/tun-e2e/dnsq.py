"""Send one A query for argv[2] to argv[1]:53 over UDP (TCP with a third
argument "tcp"); print the first answer IP."""
import random
import socket
import struct
import sys

server, name = sys.argv[1], sys.argv[2]
qid = random.randint(0, 65535)
q = struct.pack(">HHHHHH", qid, 0x0100, 1, 0, 0, 0)
for part in name.split("."):
    q += bytes([len(part)]) + part.encode()
q += b"\x00" + struct.pack(">HH", 1, 1)
if sys.argv[3:] == ["tcp"]:
    s = socket.create_connection((server, 53), 4)
    s.sendall(struct.pack(">H", len(q)) + q)
    f = s.makefile("rb")
    data = f.read(struct.unpack(">H", f.read(2))[0])
else:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(4)
    s.sendto(q, (server, 53))
    data, _ = s.recvfrom(2048)
an = struct.unpack(">H", data[6:8])[0]
i = 12
while data[i] != 0:
    i += data[i] + 1
i += 5
for _ in range(an):
    if data[i] & 0xC0 == 0xC0:
        i += 2
    else:
        while data[i] != 0:
            i += data[i] + 1
        i += 1
    typ, _, _, rdlen = struct.unpack(">HHIH", data[i:i + 10])
    i += 10
    if typ == 1:
        print(socket.inet_ntoa(data[i:i + 4]))
        sys.exit(0)
    i += rdlen
sys.exit(1)
