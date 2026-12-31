#!/usr/bin/env python3
"""Check SponsorBlock timing and fallback offline with Danny's bundled tools.

Run scripts/check-sponsorblock.py [directory containing yt-dlp, ffmpeg and ffprobe].
The only server is a loopback fixture. No site credentials or public media are used.
"""

import argparse
import hashlib
import json
import subprocess
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

ROOT = Path(__file__).resolve().parents[1]
MEDIA = ROOT / "Tests/Fixtures/media"
VIDEO_ID = "AAAAAAAAAAA"
PREFIX = hashlib.sha256(VIDEO_ID.encode()).hexdigest()[:4]
ORIGINAL = [(0, 6, "Before"), (6, 12, "After")]
SKIPPED = [(0, 3, "Before"), (3, 8, "After")]
MARKED = [(0, 3, "Before"), (3, 7, "[SponsorBlock]: Sponsor"), (7, 12, "After")]
SEGMENTS = [
    dict(segment=span, category="sponsor", actionType="skip", videoDuration=12)
    for span in ([3, 5], [4, 7])
]
CAPTIONS = {
    "vtt": b"WEBVTT\n\n00:00:04.000 --> 00:00:05.000\nInside\n\n00:00:08.000 --> 00:00:09.000\nAfter\n",
    "srt": b"1\n00:00:04,000 --> 00:00:05,000\nInside\n\n2\n00:00:08,000 --> 00:00:09,000\nAfter\n",
}


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/movie.mp4":
            self.server.transfers += 1
            body, kind = self.server.movie, "video/mp4"
        elif url.path in ("/en.vtt", "/en.srt"):
            body, kind = CAPTIONS[url.path[-3:]], "text/plain"
        elif url.path.startswith("/api/"):
            self.server.lookups.append((url.path, parse_qs(url.query)))
            if self.server.status != 200:
                self.send_error(self.server.status)
                return
            body = json.dumps([dict(videoID=VIDEO_ID, segments=SEGMENTS)]).encode()
            kind = "application/json"
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def verify(tools, output, expected):
    probe = subprocess.check_output([
        tools / "ffprobe", "-v", "error", "-of", "json", "-show_chapters",
        "-show_entries", "format=duration:stream=codec_type", output,
    ], timeout=15)
    info = json.loads(probe)
    streams = {s["codec_type"] for s in info["streams"]}
    check({"audio", "video"} <= streams, f"{output.name} lost a stream")
    duration = float(info["format"]["duration"])
    check(abs(duration - expected[-1][1]) < 0.15, f"Unexpected duration {duration}")
    chapters = [
        (float(c["start_time"]), float(c["end_time"]), c["tags"]["title"])
        for c in info["chapters"]
    ]
    check(chapters == expected, f"{output.name} has unexpected chapters {chapters}")
    print(f"  ✓ {output.stem} ({duration:.3f} s, {len(chapters)} chapters)", flush=True)


def exercise(tools, folder, server, name, action, expected, captions=None, status=200):
    server.transfers, server.lookups, server.status = 0, [], status
    base = f"http://127.0.0.1:{server.server_port}"
    metadata = dict(
        id=VIDEO_ID, title="Workshop", extractor="youtube", extractor_key="Youtube",
        duration=12, ext="mp4", url=f"{base}/movie.mp4",
        chapters=[dict(start_time=start, end_time=end, title=title) for start, end, title in ORIGINAL],
    )
    args = [
        tools / "yt-dlp", "--ignore-config", "--no-update", "--no-cache-dir",
        "--no-plugin-dirs", "--proxy", "", "--no-playlist", "--playlist-items", "1",
        "--no-clean-info-json", "--load-info-json", "fixture.json", "--ffmpeg-location", tools,
        "--extractor-retries", "0", "--retries", "0", "--no-overwrites", "--embed-chapters",
        "--newline", "--progress", "--progress-template", "postprocess:@PP|%(progress.postprocessor)s|%(progress.status)s",
        "--print", "after_move:%(playlist_index&TRACK|FILE)s:%(filepath)s", "-o", f"{name}.%(ext)s",
    ]
    if captions:
        metadata["subtitles"] = {"en": [dict(ext=captions, url=f"{base}/en.{captions}")]}
        args += [
            "--write-subs", "--sub-langs", "en", "--sub-format", "vtt/srt/best", "--abort-on-error",
            "--print", "video:@SUBTITLES", "--print", "before_dl:@MEDIA",
        ]
    (folder / "fixture.json").write_text(json.dumps(metadata), encoding="utf-8")

    def run(extra):
        return subprocess.run(
            args + extra, cwd=folder, timeout=120, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )

    extra = ["--sponsorblock-api", base, f"--sponsorblock-{action}", "sponsor"] if action else []
    result = run(extra)
    if status == 503:
        # yt-dlp may have saved the media before reporting the failed lookup.
        check(result.returncode == 1 and "@PP|SponsorBlock|started" in result.stdout
              and "@PP|SponsorBlock|finished" not in result.stdout
              and "Unable to communicate with SponsorBlock API" in result.stdout, result.stdout)
        result = run([])
    check(result.returncode == 0 and "FILE:" in result.stdout, result.stdout)
    check(server.transfers == 1, f"{name} fetched the media {server.transfers} times")
    check(len(server.lookups) == int(bool(action)), f"{name} made unexpected lookups")
    if action:
        path, query = server.lookups[0]
        check(path == f"/api/skipSegments/{PREFIX}", "Unexpected lookup path")
        check(json.loads(query["categories"][0]) == ["sponsor"], "Unexpected categories")
    if captions:
        sidecar = folder / f"{name}.en.{captions}"
        check(sidecar.read_bytes() == CAPTIONS[captions], f"{name} changed subtitle timing")
    verify(tools, folder / f"{name}.mp4", expected)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tools", type=Path, nargs="?", default=ROOT / "Resources/bin")
    tools = parser.parse_args().tools.resolve()
    with tempfile.TemporaryDirectory() as scratch, HTTPServer(("127.0.0.1", 0), Fixture) as server:
        folder = Path(scratch)
        movie = folder / "source.mp4"
        subprocess.run([
            tools / "ffmpeg", "-nostdin", "-v", "error",
            "-stream_loop", "5", "-i", MEDIA / "video-h264.mp4",
            "-stream_loop", "5", "-i", MEDIA / "audio-aac.m4a",
            "-c", "copy", "-t", "12", movie,
        ], check=True, timeout=15)
        server.movie = movie.read_bytes()
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            exercise(tools, folder, server, "off", None, ORIGINAL)
            exercise(tools, folder, server, "skip", "remove", SKIPPED)
            # Captions keep the entire timeline, including cues inside sponsor segments.
            for ext in CAPTIONS:
                exercise(tools, folder, server, f"mark-{ext}", "mark", MARKED, ext)
            exercise(tools, folder, server, "no-segments", "remove", ORIGINAL, status=404)
            exercise(tools, folder, server, "lookup-failure", "mark", ORIGINAL, "vtt", status=503)
        finally:
            server.shutdown()
            worker.join()


if __name__ == "__main__":
    main()
