"""Phone Audio: plays the plugged-in iPhone's sound on the Mac. Mac Tweaks starts this only while AirPods are the Mac's output and ends it
(SIGINT, or its stdin closing) when they leave; the stream is stopped on the phone either way.
Uses the iOS 27 CoreDevice display service audio stream (no 09:41 demo bar; iOS shows a purple pill)."""
import asyncio, contextlib, fcntl, logging, os, signal, sys, threading, time, uuid
from pymobiledevice3.remote.rsd_tunnel import PreferredRsdTunnel
from pymobiledevice3.remote.core_device.display_service import DisplayService
from pymobiledevice3.remote.core_device.screen_stream import open_media_receiver
from pymobiledevice3.remote.core_device.aac_eld import AACELDDecoder
from pymobiledevice3.remote.core_device.audio_player import AudioQueuePlayer
from pymobiledevice3.remote.core_device import rtp as ss
from pymobiledevice3.usbmux import list_devices

log = logging.getLogger("phoneaudio")

async def phone_usb():
    try: return any(d.connection_type == "USB" for d in await list_devices())
    except Exception: return False

async def want():
    return await phone_usb()

async def stream_once():
    """Run one audio session until AirPods/phone go away. Returns normally on stop."""
    async with PreferredRsdTunnel() as rsd:
        sender_ip = rsd.service.address[0]
        svc = DisplayService(rsd); await svc.connect()
        transport, rip = open_media_receiver(svc, (4 * 1024 * 1024, 1024 * 1024))
        try:
            ans = await svc.start_audio_stream(receiver_ip=rip, receiver_port=transport.port, sender_ip=sender_ip,
                                               client_session_id=uuid.uuid4())
            cfg = ans["connection"].get("streamConfig", {})
            local_ssrc, remote_ssrc = int(cfg.get("RemoteSSRC", 0)), int(cfg.get("LocalSSRC", 0))
            dest = (sender_ip, int(cfg.get("SourcePort", 0)))
            log.info("stream up (mode %s)", cfg.get("AudioStreamMode"))
            dec, player = AACELDDecoder(), AudioQueuePlayer()
            st = {"seq": 0, "n": 0, "pcm": 0, "peak": 0}
            async def rx():
                errs = 0
                nonlocal dec
                while True:
                    data = await transport.recv()
                    p = ss.rtp_payload(data)
                    if p is None: continue
                    st["seq"] = ss.extend_sequence(st["seq"], int.from_bytes(data[2:4], "big")); st["n"] += 1
                    if not p: continue
                    try: pcm = dec.decode(p); errs = 0
                    except Exception:
                        errs += 1
                        if errs >= 5: dec = AACELDDecoder(); errs = 0
                        continue
                    if pcm:
                        player.play(pcm); st["pcm"] += 1
                        mv = memoryview(pcm).cast("h"); st["peak"] = max(st["peak"], max(abs(x) for x in mv[::64]))
            async def rr():
                while True:
                    await asyncio.sleep(1.0)
                    with contextlib.suppress(OSError):
                        await transport.sendto(ss.rtcp_receiver_report(local_ssrc, remote_ssrc, st["seq"]) + ss.rtcp_sdes(local_ssrc), *dest)
            tasks = [asyncio.create_task(rx()), asyncio.create_task(rr())]
            last = time.monotonic()
            try:
                while await want():
                    if any(t.done() for t in tasks): log.warning("stream task ended"); break
                    await asyncio.sleep(2)
                    if time.monotonic() - last > 300:
                        log.debug("alive rtp=%d decoded=%d peak=%d", st["n"], st["pcm"], st["peak"]); st["peak"] = 0; last = time.monotonic()
            finally:
                for t in tasks: t.cancel()
                with contextlib.suppress(Exception): player.close()
        finally:
            with contextlib.suppress(Exception): await asyncio.wait_for(svc.stop_media_stream(stop_all=True), 3)
            transport.close()
            with contextlib.suppress(Exception): await asyncio.wait_for(svc.close(), 2)
            log.info("stream stopped")

async def main():
    backoff = 2
    while True:
        if await want():
            t0 = time.monotonic()
            try: await stream_once()
            except Exception as e: log.warning("session failed: %s", e)
            backoff = 2 if time.monotonic() - t0 > 60 else min(backoff * 2, 120)
            await asyncio.sleep(backoff)
        else:
            await asyncio.sleep(2)

def run():
    lock = os.path.expanduser("~/Library/Application Support/Mac Tweaks/phone-audio.lock")
    os.makedirs(os.path.dirname(lock), exist_ok=True)
    fd = os.open(lock, os.O_CREAT | os.O_RDWR)
    try: fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        log.warning("another copy is already running"); sys.exit(3)
    loop = asyncio.new_event_loop()
    task = loop.create_task(main())
    for sig in (signal.SIGINT, signal.SIGTERM): loop.add_signal_handler(sig, task.cancel)
    def watch_parent():                     # Mac Tweaks quit or crashed: its end of stdin closes
        with contextlib.suppress(Exception): sys.stdin.buffer.read()
        loop.call_soon_threadsafe(task.cancel)
    threading.Thread(target=watch_parent, daemon=True).start()
    with contextlib.suppress(asyncio.CancelledError): loop.run_until_complete(task)
    logging.shutdown()
    os._exit(0)                              # the stdin reader thread is still blocked; exiting normally would crash in finalization

if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    for n in ("pymobiledevice3", "asyncio"): logging.getLogger(n).setLevel(logging.WARNING)
    run()
