"""Real traffic for firewall-real.sh. Runs inside a network namespace, so it needs no image.

serve ADDRESS PORT/PROTO...  listens there: accepts TCP, answers each UDP packet from that address
ask ADDRESS PORT/PROTO...    prints one line per port: "PORT/PROTO yes" when an answer came, or "no"
"""

import socket
import sys
import threading

WAIT = 3


def split(port):
    number, proto = port.split("/")
    return int(number), proto


def serve_tcp(server):
    while True:
        server.accept()[0].close()


def serve_udp(server):
    while True:
        data, peer = server.recvfrom(64)
        server.sendto(data, peer)


def serve(address, ports):
    threads = []
    for number, proto in map(split, ports):
        if proto == "tcp":
            server = socket.create_server((address, number), backlog=16)
            target = serve_tcp
        else:
            server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            server.bind((address, number))
            target = serve_udp
        threads.append(threading.Thread(target=target, args=(server,)))
    for thread in threads:
        thread.start()
    print("ready", flush=True)


def answers(address, number, proto):
    kind = socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM
    with socket.socket(socket.AF_INET, kind) as client:
        client.settimeout(WAIT)
        try:
            client.connect((address, number))
            if proto == "udp":
                client.send(b"ping")
                return client.recv(64) == b"ping"
        except OSError:
            return False
        return True


mode, where, *wanted = sys.argv[1:]
if mode == "serve":
    serve(where, wanted)
else:
    for port in wanted:
        print(port, "yes" if answers(where, *split(port)) else "no")
