"""Loopback Spotify lookup and local Apple-event playback synchronization."""
from __future__ import annotations

from dataclasses import dataclass, replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
import signal
from pathlib import Path
import re
import subprocess
import threading
import time
import unicodedata
import uuid
import sys
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import parse_qs, urlparse

MUSIC = "Apple Music"
SPOTIFY = "Spotify"
BUNDLES = {MUSIC: "com.apple.Music", SPOTIFY: "com.spotify.client"}
OPPOSITE = {MUSIC: SPOTIFY, SPOTIFY: MUSIC}
ORIGIN = "https://xpui.app.spotify.com"
CIDER = "http://127.0.0.1:10767"
PORT = 47872
TRACK_ID = re.compile(r"spotify:track:[A-Za-z0-9]{22}")
DATA = Path.home() / "Library/Application Support/Playback Mirror"
SEP = chr(31)


@dataclass(frozen=True)
class Track:
    id: str
    title: str
    artist: str
    album: str
    duration: float


@dataclass(frozen=True)
class State:
    playing: bool
    track: Track | None
    position: float
    volume: int
    muted: bool
    plays: int | None = None


def normalize(text):
    text = ''.join(c for c in unicodedata.normalize("NFKD", text.casefold()) if not unicodedata.combining(c))
    return ' '.join(re.findall(r"[^\W_]+", text))


def number(value):
    return float(value.strip().replace(",", "."))


def match_score(a, b):
    if normalize(a.title) != normalize(b.title):
        return None
    artists_left = {normalize(item) for item in re.split(r"\s*[,;]\s*|\s+(?:feat\.?|featuring|ft\.?)\s+", a.artist, flags=re.I)}
    artists_right = {normalize(item) for item in re.split(r"\s*[,;]\s*|\s+(?:feat\.?|featuring|ft\.?)\s+", b.artist, flags=re.I)}
    album_match = bool(a.album) and normalize(a.album) == normalize(b.album)
    if not ((artists_left & artists_right) - {""}):
        return None
    gap = abs(a.duration - b.duration) if a.duration and b.duration else 0
    if gap > 4:
        return None
    return (5 if album_match else 0) - gap


def best_match(source, candidates):
    scored = [(score, candidate) for candidate in candidates if (score := match_score(source, candidate)) is not None]
    return max(scored, key=lambda match: match[0])[1] if scored else None


class LocalPlayers:
    @staticmethod
    def source(platform, body):
        return f'''on run argv
if application id "{BUNDLES[platform]}" is not running then return "closed"
with timeout of 3 seconds
tell application id "{BUNDLES[platform]}"
{body}
end tell
end timeout
end run'''

    def script(self, platform, body, args=()):
        source = self.source(platform, body)
        result = subprocess.run(["/usr/bin/osascript", "-", *map(str, args)], input=source, text=True,
                                capture_output=True, timeout=6)
        if result.returncode:
            if "-1743" in result.stderr or "Not authorized" in result.stderr:
                raise RuntimeError(f"Allow Playback Mirror to control {platform} in System Settings → Privacy & Security → Automation.")
            raise RuntimeError(f"{platform} did not respond to playback automation.")
        return result.stdout.rstrip("\n")

    def snapshot(self, platform):
        spotify = platform == SPOTIFY
        ident = "id" if spotify else "persistent ID"
        mute = "((sound volume) is 0)" if spotify else "(mute or ((sound volume) is 0))"
        plays = "" if spotify else "try\nset end of results to (get played count of t)\nend try"
        raw = self.script(platform, f'''
set currentPosition to 0
try
    set currentPosition to player position
end try
set results to {{(player state as text), sound volume, {mute}, currentPosition}}
try
    set t to current track
    set results to results & {{(get {ident} of t), (get name of t), (get artist of t), (get album of t), (get duration of t)}}
    {plays}
end try
set AppleScript's text item delimiters to ASCII character 31
return results as text
''')
        if raw == "closed":
            return None
        values = raw.split(SEP)
        track = None
        if len(values) >= 9 and "missing value" not in values[4:9]:
            ident, title, artist, album, duration = values[4:9]
            seconds = number(duration)
            if spotify and seconds > 1000:
                seconds /= 1000
            if (not spotify or TRACK_ID.fullmatch(ident)) and title and artist:
                track = Track(ident, title, artist, album, seconds)
        return State(values[0] == "playing", track, 0.0 if values[3] in ("", "missing value") else number(values[3]), int(values[1]), values[2].lower() == "true", int(values[9]) if len(values)>9 and values[9].isdigit() else None)

    def handoff(self, incoming, volume):
        # Both players already running. Raise the incoming app before silencing the outgoing one.
        if volume <= 0:
            raise RuntimeError("Cannot transfer a muted signal")
        if incoming == SPOTIFY and volume < 20:
            volume = round(11.2 + volume * .44)
        elif incoming == MUSIC and volume < 20:
            volume = max(1,round((volume-11.2)/.44))
        set_level = f"set sound volume to {min(100,volume)}"
        if incoming == MUSIC:
            set_level += "\nset mute to false"
        check = "if (player state is playing) and (sound volume > 0)" + (" and (not mute)" if incoming == MUSIC else "") + ' then return "ready"'
        if self.script(incoming, set_level + "\n" + check) != "ready":
            raise RuntimeError("Waiting for the incoming player volume")
        self.silence(OPPOSITE[incoming])

    def front(self):
        """The music app the user has brought to the front, if either (no permission needed)."""
        try:
            asn = subprocess.run(["/usr/bin/lsappinfo", "front"], capture_output=True, text=True, timeout=2).stdout.strip()
            info = subprocess.run(["/usr/bin/lsappinfo", "info", "-only", "bundleid", asn], capture_output=True, text=True, timeout=2).stdout
        except (OSError, subprocess.TimeoutExpired):
            return None
        return next((name for name, bundle in BUNDLES.items() if bundle in info), None)

    def music_context(self):
        name = self.script(MUSIC, """
try
    if special kind of current playlist is none then return name of current playlist
end try
return ""
""")
        return "" if name == "closed" else name

    def start_in(self, track, playlist):
        """Play the song inside the playlist of that name, so what comes next is the same too."""
        return self.script(MUSIC, """
repeat with p in (every user playlist whose name is (item 2 of argv))
    set old to false
    try
        set old to (name of parent of p) contains "Old copies"
    end try
    if not old then
        try
            play (first track of p whose persistent ID is (item 1 of argv))
            return "ok"
        end try
    end if
end repeat
return "no"
""", (track.id, playlist)) == "ok"

    def silence(self, platform):
        self.script(platform, "set sound volume to 0" if platform == SPOTIFY else "set mute to true")

    def restore(self, platform, volume, muted):
        if platform == SPOTIFY:
            result = self.script(platform, "set sound volume to (item 1 of argv as integer)", (volume,))
        else:
            result = self.script(platform, "set mute to ((item 1 of argv) is \"true\")", (str(muted).lower(),))
        return result != "closed"

    def pause(self, platform):
        self.script(platform, "pause")

    def resume(self, platform):
        self.script(platform, "play")

    def seek(self, platform, position):
        self.script(platform, "set player position to ((item 1 of argv) as real)", (round(position, 2),))

    def start(self, platform, track):
        if platform == SPOTIFY:
            if not TRACK_ID.fullmatch(track.id):
                raise ValueError("Invalid Spotify track ID.")
            raise RuntimeError("Spotify playback requires its background bridge")
        else:
            self.script(platform, '''
set t to first track of library playlist 1 whose persistent ID is (item 1 of argv)
play t with once
''', (track.id,))

    def apple_matches(self, source):
        data = self.script(MUSIC, '''
set found to search library playlist 1 for (item 1 of argv) only songs
set candidateCount to count of found
if candidateCount > 35 then set candidateCount to 35
set outputs to {}
repeat with n from 1 to candidateCount
    set t to item n of found
    try
        set AppleScript's text item delimiters to ASCII character 31
        set end of outputs to ({(get persistent ID of t), (get name of t), (get artist of t), (get album of t), (get duration of t)} as text)
    end try
end repeat
set AppleScript's text item delimiters to ASCII character 30
return outputs as text
''', (source.title,))
        tracks = []
        for record in data.split(chr(30)):
            parts = record.split(SEP)
            if len(parts) == 5:
                tracks.append(Track(*parts[:4], number(parts[4])))
        return tracks


class SpotifyBridge:
    def __init__(self):
        self.pending = None
        self.response = None
        self.seen = 0.0
        self.lock = threading.Lock()
        self.context = ""
        self.order = None

    def request(self, track):
        with self.lock:
            self.response = None
            self.pending = {"id": uuid.uuid4().hex, "title": track.title, "artist": track.artist}
            return self.pending["id"]

    def poll(self):
        with self.lock:
            self.seen = time.monotonic()
            return self.pending

    def submit(self, body):
        with self.lock:
            if self.pending and body.get("id") == self.pending["id"]:
                self.response = body
                self.pending = None

    def read(self, token):
        with self.lock:
            if not self.response or self.response.get("id") != token:
                return None
            return self.response


class Mirror:
    def __init__(self, players, bridge, volume_file=None):
        self.volume_file = volume_file
        self.players = players
        self.bridge = bridge
        self.leader = None
        self.enabled = True
        self.status = "Waiting for playback"
        self.last = {}
        self.saved = {}
        self.command = None
        self.pending = None
        self.cache = {}
        self.expected = None
        self.started = 0.0
        self.retry_after = 0.0
        self.pair = None
        self.front_seen = None
        self.desired = None
        self.wake = threading.Event()
        self.pool = ThreadPoolExecutor(max_workers=2)
        self.focus = None
        self.drift_until = 0

    def save_volumes(self):
        if self.volume_file is not None:
            temp = self.volume_file.with_suffix(".tmp")
            temp.write_text(json.dumps(self.saved))
            temp.replace(self.volume_file)

    def restore_before_start(self):
        if self.volume_file is None or not self.volume_file.exists():
            return
        try:
            self.saved.update(json.loads(self.volume_file.read_text()))
        except (ValueError, OSError):
            return
        for platform in list(self.saved):
            state = self.players.snapshot(platform)
            if state and state.playing and state.muted:
                other = self.players.snapshot(OPPOSITE[platform])
                if other and other.playing and not other.muted: continue
            self.release(platform, pause=True)

    def mute(self, platform, state):
        if platform not in self.saved:
            self.saved[platform] = (state.volume, state.muted)
            self.save_volumes()
        if not state.muted:
            self.players.silence(platform)

    def release(self, platform, *, pause=False):
        if platform not in self.saved:
            return
        if pause:
            self.players.pause(platform)
        if self.players.restore(platform, *self.saved[platform]) is False:
            return
        del self.saved[platform]
        self.save_volumes()

    def set_leader(self, platform):
        if self.leader == platform:
            return
        with self.bridge.lock: self.bridge.order = None
        self.leader = platform
        self.pending = self.expected = self.pair = None
        self.started = self.retry_after = 0.0

    def lookup(self, follower, source):
        key = (follower, source)
        if key in self.cache:
            return True, self.cache[key]
        if follower == MUSIC:
            result = best_match(source, self.players.apple_matches(source))
        else:
            if not self.bridge.seen or time.monotonic() - self.bridge.seen > 10:
                self.status = "Open Spotify with the Playback Mirror extension loaded"
                return False, None
            if not self.pending or self.pending[:2] != key or time.monotonic() - self.pending[3] > 15:
                self.pending = (*key, self.bridge.request(source), time.monotonic())
            response = self.bridge.read(self.pending[2])
            if not response:
                self.status = "Looking up the matching Spotify track"
                return False, None
            if response.get("error"):
                self.status = "Spotify catalog search is unavailable"
                return False, None
            candidates = []
            for item in response.get("tracks", ()):
                if not isinstance(item, dict) or not TRACK_ID.fullmatch(item.get("id", "")):
                    continue
                try:
                    candidates.append(Track(item["id"], item["title"], item["artist"], item["album"], item["duration"]))
                except (KeyError, TypeError):
                    continue
            result = best_match(source, candidates)
        if len(self.cache) >= 500:
            self.cache.pop(next(iter(self.cache)))
        if result is not None: self.cache[key] = result
        return True, result

    def start_with_context(self, follower, track):
        try:
            if follower == MUSIC and self.bridge.context and hasattr(self.players, "start_in"):
                if self.players.start_in(track, self.bridge.context):
                    return
        except (RuntimeError, subprocess.TimeoutExpired):
            pass
        if follower == SPOTIFY and isinstance(self.players,LocalPlayers):
            if time.monotonic() - self.bridge.seen >= 6:
                raise RuntimeError("Waiting for Spotify's background bridge")
            with self.bridge.lock:
                self.bridge.order = {"id":uuid.uuid4().hex,"uri":track.id,"playlist":None}
            return
        self.players.start(follower, track)

    def step(self):
        command, self.command = self.command, None
        if command == "disable":
            self.enabled = False
        elif command == "enable":
            self.enabled = True
            self.set_leader(None)

        if not self.enabled:
            for platform in list(self.saved):
                self.release(platform, pause=True)
            self.status = "Sync off"
            return

        def sample(platform):
            state = self.players.snapshot(platform)
            return state, time.monotonic()
        reads = {k:self.pool.submit(sample,k) for k in BUNDLES}
        samples = {k:v.result() for k,v in reads.items()}
        now = time.monotonic()
        snapshots = {k:(replace(v,position=v.position+now-at) if v and v.playing else v) for k,(v,at) in samples.items()}
        previous, self.last = self.last, snapshots
        if command in BUNDLES:
            self.desired = command

        if self.leader and snapshots[self.leader] is None:
            follower = OPPOSITE[self.leader]
            self.release(follower, pause=True)
            self.set_leader(None)

        active = [platform for platform, s in snapshots.items() if s and s.playing and s.track]
        if len(active) == 2 and all(snapshots[k].muted or snapshots[k].volume == 0 for k in active):
            # A user mute wins. Never leave a second player running muted.
            self.players.pause(OPPOSITE[self.leader or self.focus or SPOTIFY])
            self.status = "Muted · mirror paused"
            return
        if self.leader is None and active:
            audible = [platform for platform in active if not snapshots[platform].muted]
            if audible:
                self.set_leader(audible[0])
        if self.leader is None:
            self.status = "Waiting for playback"
            return

        front = self.focus if "--managed" in sys.argv else self.players.front()
        if front != self.front_seen:
            self.front_seen = front
            if front: self.desired = front
        if self.desired == self.leader: self.desired = None
        target = self.desired
        current = snapshots[self.leader]
        other = snapshots.get(target)
        if target and other and other.playing and other.track and current:
            before = previous.get(target)
            selected = before and (not before.playing or before.track != other.track)
            # A fresh user selection in the focused app wins over the old pair.
            if selected and other.track != self.expected and (not current.track or match_score(current.track,other.track) is None):
                if current.volume > 0 and not current.muted and hasattr(self.players,"handoff"):
                    self.players.handoff(target,current.volume)
                    self.saved.pop(target,None)
                    self.saved[self.leader] = (current.volume,False)
                    self.save_volumes()
                    self.set_leader(target)
                    self.desired = None
                    return
        if target and current and other and current.playing and current.track and other.playing and other.track and match_score(current.track,other.track) is not None:
            delta = other.position-current.position
            if -0.07 <= delta <= 0.21 and other.position > 0 and not current.muted:
                old = self.leader
                if hasattr(self.players,"handoff"):
                    self.players.handoff(target, current.volume)
                    self.saved.pop(target,None)
                    self.saved[old] = (current.volume,False)
                    self.save_volumes()
                else:
                    self.release(target)
                    self.mute(old,current)
                self.set_leader(target)
                self.desired = None
                self.status = f"Listening to {target} · {old} muted"
                return

        follower = OPPOSITE[self.leader]
        lead, follow = snapshots[self.leader], snapshots[follower]
        if lead and not lead.playing and follow and follow.playing and follow.track:
            before = previous.get(follower)
            prior = previous.get(self.leader)
            if command not in BUNDLES and before and not before.playing and (not prior or not prior.playing):
                self.set_leader(follower)
                follower = OPPOSITE[self.leader]
                lead, follow = follow, lead

        if lead and lead.playing and (lead.muted or lead.volume <= 0):
            if follow and follow.playing and not follow.muted and follow.volume > 0:
                self.set_leader(follower)
                self.saved.pop(follower, None)
                self.save_volumes()
                return
            if self.leader in self.saved:
                wanted = self.saved[self.leader]
                fallback = self.saved.get(follower, (0,True))
                volume = wanted[0] if wanted[0] > 0 and not wanted[1] else fallback[0]
                if volume > 0:
                    if self.leader == MUSIC:
                        self.players.script(MUSIC, f"set sound volume to {volume}\nset mute to false")
                    else:
                        self.players.restore(SPOTIFY, volume, False)
                    self.saved.pop(self.leader,None)
                    self.save_volumes()
                    return
            self.status = "Muted · mirror paused"
            return
        if follow and follow.playing and lead and lead.playing:
            self.mute(follower, follow)
            follow = replace(follow, muted=True)
        self.release(self.leader)

        if lead is None or not lead.playing:
            if follow and follow.playing:
                self.players.pause(follower)
            self.status = f"{self.leader} paused"
            self.started = 0.0
            return
        if follow is None:
            self.status = f"Listening to {self.leader} · open {follower} to sync"
            return
        if lead.track is None:
            self.status = f"No song available from {self.leader}"
            return

        now = time.monotonic()
        new_pair = (follower, lead.track)
        if self.pair != new_pair:
            self.expected = None
            self.pair = new_pair
            self.started = self.retry_after = 0.0

        if not self.expected and follow.track and match_score(lead.track, follow.track) is not None:
            self.expected = follow.track
        if not self.expected:
            if follow.playing:
                self.players.pause(follower)
            if now < self.retry_after: return
            done, self.expected = self.lookup(follower, lead.track)
            if done and not self.expected: self.retry_after = now + 15
            if not done:
                return
            if not self.expected:
                self.status = f"No matching song in {'your Apple Music library' if follower == MUSIC else 'Spotify'}"
                return

        self.mute(follower, follow)
        if not follow.playing or not follow.track or follow.track.id != self.expected.id:
            if now < self.retry_after or (lead.track.duration and lead.track.duration - lead.position < 3):
                return
            self.retry_after = now + 5.0
            if follow.track and follow.track.id == self.expected.id and follower != SPOTIFY:
                self.players.resume(follower)
            else:
                self.start_with_context(follower, self.expected)
            self.started = now
            self.status = f"Starting muted {follower}"
            return

        drift = follow.position - lead.position
        if (abs(drift) > .40 or (self.desired == follower and not -.07 <= drift <= .21)) and (
            self.expected.duration == 0 or lead.position < self.expected.duration - 1
        ) and now > self.drift_until:
            self.players.seek(follower, max(0, lead.position + time.monotonic() - samples[self.leader][1] + .12))
            self.drift_until = now + .85
        self.started = 0.0
        self.status = f"Listening to {self.leader} · {follower} muted"


class Waves:
    """Song shapes for Cider: asked for by ISRC, worked out by the Spotify extension, kept on disk."""

    def __init__(self, path):
        self.path = path
        self.lock = threading.Lock()
        self.wanted = {}
        try:
            self.have = json.loads(path.read_text())
        except (ValueError, OSError):
            self.have = {}

    def ask(self, code, title, artist):
        with self.lock:
            if code in self.have:
                return self.have[code]
            self.wanted[code] = {"isrc": code, "title": title[:200], "artist": artist[:200]}
            return None

    def next(self):
        with self.lock:
            return self.wanted.pop(next(reversed(self.wanted))) if self.wanted else None

    def put(self, code, bins):
        if not re.fullmatch(r"[A-Z0-9]{12}", code) or not isinstance(bins, list) or len(bins) > 600:
            return
        with self.lock:
            self.have[code] = [max(0, min(99, int(v))) for v in bins]
            while len(self.have) > 3000:
                self.have.pop(next(iter(self.have)))
            temp = self.path.with_suffix(".tmp")
            temp.write_text(json.dumps(self.have))
            temp.replace(self.path)


def serve():
    DATA.mkdir(parents=True,exist_ok=True)
    if not (DATA / "bridge-key").exists():
        (DATA / "bridge-key").write_text(uuid.uuid4().hex)
    key = (DATA / "bridge-key").read_text().strip()
    waves = Waves(DATA / "waves.json")
    bridge = SpotifyBridge()
    mirror = Mirror(LocalPlayers(), bridge, DATA / "muted-volumes.json")
    finished = threading.Event()
    stopping = threading.Event()

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self, value=None, status=200):
            body = json.dumps(value).encode() if value is not None else b""
            self.send_response(status)
            if self.headers.get("Origin") in (ORIGIN, CIDER):
                self.send_header("Access-Control-Allow-Origin", self.headers.get("Origin"))
                self.send_header("Access-Control-Allow-Private-Network", "true")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "X-Mirror-Key, Content-Type")
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if body:
                self.wfile.write(body)

        def valid(self, origin):
            return self.headers.get("Origin") == origin and self.headers.get("X-Mirror-Key") == key

        def do_OPTIONS(self):
            self.respond(status=204 if self.headers.get("Origin") in (ORIGIN, CIDER) else 403)

        def do_GET(self):
            url = urlparse(self.path)
            if url.path == "/wave" and self.headers.get("X-Mirror-Key") == key:
                q = {k: v[0] for k, v in parse_qs(url.query).items()}
                code = q.get("isrc", "").upper()
                if not re.fullmatch(r"[A-Z0-9]{12}", code):
                    return self.respond(status=400)
                spotify_here = time.monotonic() - bridge.seen < 6
                return self.respond({"bins": waves.ask(code, q.get("title", ""), q.get("artist", "")), "spotify": spotify_here})
            if self.path == "/spotify" and self.valid(ORIGIN):
                with bridge.lock:
                    order, bridge.order = bridge.order, None
                return self.respond({"request": bridge.poll(), "play": order, "wave": waves.next()})
            if self.path == "/status" and self.valid(None):
                return self.respond({"enabled": mirror.enabled, "status": mirror.status, "leader": mirror.leader})
            self.respond(status=403)

        def do_POST(self):
            length = int(self.headers.get("Content-Length", 0))
            if length <= 0 or length > 65536:
                return self.respond(status=400)
            try:
                payload = json.loads(self.rfile.read(length))
                if not isinstance(payload, dict):
                    return self.respond(status=400)
            except ValueError:
                return self.respond(status=400)
            if self.path == "/spotify" and self.valid(ORIGIN):
                if "wave" in payload:
                    waves.put(str(payload["wave"]), payload.get("bins"))
                    return self.respond({})
                if "context" in payload:
                    bridge.context = str(payload["context"])[:200]
                    return self.respond({})
                bridge.submit(payload)
                return self.respond({})
            if self.path == "/command" and self.valid(None):
                command = payload.get("command")
                if command in ("enable", "disable", MUSIC, SPOTIFY):
                    mirror.command = command
                    return self.respond({})
            self.respond(status=403)

    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)

    def monitor():
        try:
            mirror.restore_before_start()
        except (RuntimeError, OSError, subprocess.TimeoutExpired) as error:
            mirror.status = str(error)
        published = None
        while not stopping.is_set():
            try:
                mirror.step()
            except (RuntimeError, ValueError, IndexError, TypeError, OSError, subprocess.TimeoutExpired) as error:
                mirror.status = str(error)
            music = mirror.last.get(MUSIC)
            message = mirror.status
            if music and music.playing and music.plays is not None:
                message += f" · Apple Music Plays {music.plays}"
            if published != message:
                published = message
                (DATA / "status.txt").write_text(published)
            mirror.wake.wait(.12 if mirror.desired else .45 if mirror.leader else 1)
            mirror.wake.clear()
        try:
            mirror.command = "disable"
            mirror.step()
        except (RuntimeError, OSError, subprocess.TimeoutExpired):
            pass
        finally:
            finished.set()

    def stop(_signal, _frame):
        stopping.set()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, stop)
    if "--managed" in sys.argv:
        def events():
            for line in sys.stdin:
                key = line.strip()
                if key in BUNDLES:
                    mirror.focus = key
                    mirror.front_seen = None
                    mirror.wake.set()
            stop(None,None)
        threading.Thread(target=events,daemon=True).start()
    threading.Thread(target=monitor, daemon=True).start()
    server.serve_forever()
    finished.wait(7)


if __name__ == "__main__":
    os.umask(0o077)
    serve()
