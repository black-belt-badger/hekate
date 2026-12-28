"""Loopback HTTP host for the executable Haskell client.

Each POST has a distinct socket, one reader, and at most one read credit.
The caller owns protocol semantics and signals completion even on timeout.
"""
import base64
import http.client
import socket
import json
import threading


def exchange(port, frame, receive, send, width=211, control=False):
    ident = frame["exchange"]
    headers = dict(frame["headers"])
    close_key = "controlClosed" if control else "closed"
    pull_key = "controlPull" if control else "pull"
    headers.update({"Accept":"application/json, text/event-stream", "Content-Type":"application/json"})
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=4)
    conn.connect()
    sock = conn.sock
    stopped = threading.Event()
    requested = threading.Event()

    observed = {}

    def emit(**fields):
        if not stopped.is_set():
            send(dict(exchange=ident, **fields))

    def reader():
        try:
            conn.request("POST", "/mcp", frame["body"].encode(), headers)
            with conn.getresponse() as response:
                media = response.getheader("Content-Type","").split(";")[0].strip().lower()
                stream = not control and media=="text/event-stream" and response.status!=202
                observed.update(status=response.status, stream=stream)
                # Deliver the status before consuming any payload.
                fields = [(k, v.strip(" \t")) for k, v in response.getheaders()]
                emit(managed=True,status=response.status,headers=fields,stream=stream,entity=not stream)
                if not stream:
                    requested.wait()
                    if stopped.is_set():
                        return
                    if response.status!=202 and media!="application/json":
                        emit(unsupported=True)
                        return
                    expected = response.length
                    body = response.read(65537)
                    if expected is not None and len(body)<expected and len(body)<=65536:
                        emit(short=True)
                    else:
                        emit(body64=base64.b64encode(body).decode())
                    return
                while True:
                    requested.wait()
                    requested.clear()
                    if stopped.is_set():
                        return
                    chunk = response.read1(width)
                    if not chunk:
                        emit(end=True)
                        return
                    emit(chunk=base64.b64encode(chunk).decode())
        except (OSError,http.client.HTTPException,ValueError):
            if not stopped.is_set():
                try:
                    emit(short=True)
                except (OSError,ValueError):
                    pass

    worker = threading.Thread(target=reader)
    worker.start()
    try:
        while True:
            command = receive()
            if command == {close_key:ident}:
                break
            if not control and command.get("respond")==ident:
                # The parent has no outstanding pull. Retire this POST before
                # returning to its event stream, even on a rejected response.
                extra = dict(headers)
                extra["MCP-Protocol-Version"]="2025-11-25"
                child = dict(exchange=ident, headers=list(extra.items()),
                             body=json.dumps(command["response"]))
                exchange(port,child,receive,send,width,control=True)
                continue
            if command != {pull_key:ident}:
                raise ValueError("wrong exchange or control")
            requested.set()
    finally:
        stopped.set()
        requested.set()
        try:
            sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        worker.join(timeout=5)
        conn.close()
        if worker.is_alive():
            raise TimeoutError("HTTP reader did not retire")
    send(dict(exchange=ident,retired=True,control=control))
    return observed
