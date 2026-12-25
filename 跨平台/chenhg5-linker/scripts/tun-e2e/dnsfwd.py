"""A local DNS forwarder, as dnsmasq or unbound would be in /etc/resolv.conf:
listens on 127.0.0.1:53 and forwards every query to argv[1]:53.

Enhanced mode must still see these queries: the forwarder's own upstream
traffic leaves through the TUN interface and is answered there."""
import socket, sys, threading

up = sys.argv[1]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 53))

def relay(q, addr):
    u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    u.settimeout(4)
    try:
        u.sendto(q, (up, 53))
        s.sendto(u.recvfrom(2048)[0], addr)
    except OSError:
        pass
    finally:
        u.close()

while True:
    q, addr = s.recvfrom(2048)
    threading.Thread(target=relay, args=(q, addr), daemon=True).start()
