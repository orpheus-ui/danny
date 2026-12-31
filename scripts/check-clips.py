#!/usr/bin/env python3
"""Check video sections offline with Danny's bundled tools.

Run from the repository root: python3 scripts/check-clips.py [tools directory].
The local HTTP fixture measures bytes sent, including FFmpeg's read-ahead.
"""

import argparse
import json
import os
import re
import signal
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path.cwd()
MEDIA = ROOT / "Tests/Fixtures/media"
DIRECT = "[protocol~='^https?$'][ext~='^(mp4|m4a)$']"


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.server.requests.append(self.path)
        if self.path not in self.server.files:
            self.send_error(404)
            return
        movie = self.server.files[self.path]
        size = len(movie)
        requested = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        if requested and self.server.ranges:
            start, end = int(requested[1]), min(size - 1, int(requested[2] or size - 1))
            if start > end:
                self.send_error(416)
                return
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
            self.send_header("Accept-Ranges", "bytes")
        else:
            self.send_response(200)
            start, end = 0, size - 1
        self.send_header("Content-Length", str(end + 1 - start))
        self.send_header("Content-Type", "audio/mp4" if self.path.endswith(".m4a") else "video/mp4")
        self.end_headers()
        sent = 0
        try:
            # Pace writes to avoid buffering the full file before FFmpeg closes.
            for offset in range(start, end + 1, 4096):
                chunk = movie[offset:min(end + 1, offset + 4096)]
                self.wfile.write(chunk)
                sent += len(chunk)
                if start > size // 2:
                    self.server.seek.set()
                time.sleep(0.005)
        except ConnectionError:
            pass
        finally:
            self.server.transfers.append((self.path, start, sent))


def download(args, folder, cancel_at):
    # Terminating yt-dlp alone can leave its FFmpeg child reading the media.
    with subprocess.Popen(
        args, cwd=folder, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        start_new_session=True,
    ) as process:
        try:
            if cancel_at is not None:
                check(cancel_at.wait(120), "FFmpeg never sought into the source")
                os.killpg(process.pid, signal.SIGTERM)
            output, _ = process.communicate(timeout=10 if cancel_at else 120)
            return process.returncode, output
        except BaseException:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            raise


def probe(tools, path):
    return json.loads(subprocess.check_output([
        tools / "ffprobe", "-v", "error", "-of", "json", "-show_chapters",
        "-show_entries", "format=duration:stream=codec_type", path,
    ], timeout=15))


def formats(base, name):
    video = dict(ext="mp4", vcodec="avc1.4d401f", height=360)
    if name not in {"split", "audio", "unindexed"}:
        return [dict(**video, acodec="mp4a.40.2", url=f"{base}/source.mp4")]
    # Neither higher-resolution manifests nor direct unindexed media should be requested.
    decoys = [
        dict(ext="webm", vcodec="vp9", acodec="none", height=1080, url=f"{base}/video.webm"),
        dict(ext="webm", vcodec="none", acodec="opus", abr=320, url=f"{base}/audio.webm"),
    ]
    if name == "unindexed":
        return decoys
    choices = [
        dict(ext="m4a", vcodec="none", acodec="mp4a.40.2", url=f"{base}/audio.m4a"),
        dict(video, acodec="none", height=2160, protocol="m3u8_native", url=f"{base}/playlist.m3u8"),
        dict(video, acodec="none", height=4320, protocol="http_dash_segments", url=f"{base}/dash.mpd"),
    ]
    if name == "split":
        choices.append(dict(**video, acodec="none", url=f"{base}/video.mp4"))
    return choices + decoys


def exercise(tools, folder, files, name, section, decoys=None):
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.daemon_threads = False  # Join handlers before counting bytes.
        server.files, server.transfers, server.requests = {**files, **(decoys or {})}, [], []
        server.ranges = name != "no-ranges"
        server.seek = threading.Event()
        metadata = dict(
            id="cliptest", title="Synthetic", extractor="generic", extractor_key="Generic",
            duration=240, formats=formats(f"http://127.0.0.1:{server.server_port}", name),
        )
        (folder / "fixture.json").write_text(json.dumps(metadata), encoding="utf-8")
        args = [
            tools / "yt-dlp", "--ignore-config", "--no-update", "--no-cache-dir",
            "--no-plugin-dirs", "--proxy", "", "--no-playlist", "--playlist-items", "1",
            "--no-clean-info-json", "--load-info-json", "fixture.json", "--ffmpeg-location", tools,
            "--extractor-retries", "0", "--retries", "0", "--no-overwrites",
            "--newline", "--progress", "--print", "after_move:%(playlist_index&TRACK|FILE)s:%(filepath)s",
            "-f", ("(bv*+ba/b/ba)" if name == "audio" else "(bv*+ba/b)") + DIRECT,
            "--merge-output-format", "mp4/mkv",
            "-o", f"{name}.%(ext)s", "--download-sections", section,
            "--downloader-args", "ffmpeg_i:-seekable 1",
            "--downloader-args", "ffmpeg_o:-xerror -abort_on empty_output+empty_output_stream -map_chapters -1",
        ]
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            status, output = download(args, folder, server.seek if name == "cancel" else None)
        finally:
            server.shutdown()
            worker.join()
    check(set(server.requests) <= set(files), f"Unexpected {name} requests {server.requests}")
    if name == "unindexed":
        check(status != 0 and "Requested format is not available" in output, output)
        print("  ✓ unindexed WebM (no transfer)", flush=True)
        return
    sent = sum(count for _, _, count in server.transfers)
    size = sum(map(len, files.values()))
    check(sent < size // 4, f"{name} unexpectedly sent {sent}/{size} bytes")
    target = folder / ("audio.m4a" if name == "audio" else f"{name}.mp4")
    detail = f"{sent:,}/{size:,} bytes"
    if name in {"clip", "split", "audio"}:
        check(status == 0 and f"FILE:{target}" in output, output)
        sought = {path for path, start, _ in server.transfers if start > len(files[path]) // 2}
        check(sought == set(files), f"FFmpeg did not seek on every input {server.transfers}")
        info = probe(tools, target)
        expected = {"audio"} if name == "audio" else {"video", "audio"}
        check({s["codec_type"] for s in info["streams"]} == expected, info)
        check(not info["chapters"], f"{name} retained source chapters")
        duration = float(info["format"]["duration"])
        check(abs(duration - 8) < 0.3, f"Unexpected duration {duration}")
        detail = f"{duration:.3f} s, {detail}"
    else:
        check(status != 0 and "FILE:" not in output and not target.exists(), output)
        if name == "invalid":
            check(not server.transfers, "An invalid range requested the source")
        else:
            check(sent > 0, f"{name} failed before requesting media\n{output}")
    print(f"  ✓ {name} ({detail})", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tools", type=Path, nargs="?", default=ROOT / "Resources/bin")
    tools = parser.parse_args().tools.resolve()
    with tempfile.TemporaryDirectory() as scratch:
        folder = Path(scratch).resolve()
        source = folder / "source.mp4"
        chapters = folder / "chapters.ffmeta"
        chapters.write_text(";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=150000\ntitle=Original\n")
        subprocess.run([
            tools / "ffmpeg", "-nostdin", "-v", "error",
            "-stream_loop", "119", "-i", MEDIA / "video-h264.mp4",
            "-stream_loop", "119", "-i", MEDIA / "audio-aac.m4a",
            "-i", chapters, "-map_chapters", "2", "-c", "copy", "-t", "240", "-movflags", "+faststart", source,
        ], check=True, timeout=15)
        check(probe(tools, source)["chapters"], "Expected a chaptered source")
        movie = {"/source.mp4": source.read_bytes()}
        split = {}
        for selector, name in [("0:v", "video.mp4"), ("0:a", "audio.m4a")]:
            subprocess.run([
                tools / "ffmpeg", "-nostdin", "-v", "error", "-i", source,
                "-map", selector, "-c", "copy", "-movflags", "+faststart", folder / ("input-" + name),
            ], check=True, timeout=15)
            split["/" + name] = (folder / ("input-" + name)).read_bytes()

        # Live muxing omits the WebM seek index. The extractor still reports a duration.
        decoys = {}
        for track, fixture in [("video", "video-vp9.webm"), ("audio", "audio-opus.webm")]:
            webm = folder / f"{track}.webm"
            subprocess.run([
                tools / "ffmpeg", "-nostdin", "-v", "error", "-stream_loop", "119", "-i", MEDIA / fixture,
                "-t", "240", "-c", "copy", "-live", "1", webm,
            ], check=True, timeout=15)
            decoys["/" + webm.name] = webm.read_bytes()
        exercise(tools, folder, split, "split", "*120-128", decoys)
        exercise(tools, folder, {"/audio.m4a": split["/audio.m4a"]}, "audio", "*120-128", decoys)
        exercise(tools, folder, {}, "unindexed", "*232-240", decoys)
        exercise(tools, folder, movie, "clip", "*120-128")
        exercise(tools, folder, movie, "no-ranges", "*120-128")
        exercise(tools, folder, movie, "cancel", "*120-220")
        exercise(tools, folder, movie, "invalid", "*bad-128")


if __name__ == "__main__":
    main()
