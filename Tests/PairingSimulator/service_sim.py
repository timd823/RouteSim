"""Plays the iPhone's remotepairing service up to the first answer.

service_sim.py <port of the service> <port of some other service>
"""
import asyncio
import json
import sys

ANSWER = {"message": {"plain": {"_0": {"response": {"_1": {"handshake": {"_0": {}}}}}}},
          "originatedBy": "device", "sequenceNumber": 0}


async def service(reader, writer):
    try:
        assert await reader.readexactly(9) == b"RPPairing"
        size = int.from_bytes(await reader.readexactly(2), "big")
        request = json.loads(await reader.readexactly(size))
        assert "handshake" in request["message"]["plain"]["_0"]["request"]["_0"]
        answer = json.dumps(ANSWER).encode()
        writer.write(b"RPPairing" + len(answer).to_bytes(2, "big") + answer)
        await writer.drain()
        await reader.read(1)
    except (asyncio.IncompleteReadError, ConnectionError):
        pass
    finally:
        writer.close()


async def other(_reader, writer):
    writer.write(b"HTTP/1.1 400 Bad Request\r\n\r\n")
    writer.close()


async def main():
    await asyncio.start_server(service, "0.0.0.0", int(sys.argv[1]))
    await asyncio.start_server(other, "0.0.0.0", int(sys.argv[2]))
    await asyncio.Event().wait()


asyncio.run(main())
