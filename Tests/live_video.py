import pathlib
import subprocess
import sys
import tempfile
import time
from urllib.request import urlopen
import imageio_ffmpeg

def fetch(url):
    with urlopen(url, timeout=8) as response:
        return response.read()

def verify_video(data):
    decoder = subprocess.run([imageio_ffmpeg.get_ffmpeg_exe(), "-v", "error", "-i", "pipe:0",
                              "-vf", "scale=1:1,format=gray", "-f", "rawvideo", "pipe:1"],
                             input=data, capture_output=True, check=True, timeout=20)
    assert len(decoder.stdout) >= 20 and min(decoder.stdout) < 35 and max(decoder.stdout) > 220
    assert not decoder.stderr, decoder.stderr

with tempfile.TemporaryDirectory() as directory:
    path = pathlib.Path(directory) / "url"
    process = subprocess.Popen([sys.argv[1], str(path)])
    try:
        for _ in range(100):
            if path.exists():
                break
            time.sleep(0.1)
        url = path.read_text()
        for _ in range(60):
            segments = [s for s in fetch(url+"live.m3u8").decode().splitlines() if s.endswith(".ts")]
            if len(segments) >= 3:
                break
            time.sleep(0.25)
        assert len(segments) >= 3
        verify_video(b"".join(fetch(url+s) for s in segments))
        with urlopen(url+"live.ts", timeout=12) as stream:
            # A single HTTP response spans multiple audience changes.
            chunks = []
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                chunks.append(stream.read(188*32))
            payload = b"".join(chunks)
            null_packets = sum(payload[i+1:i+3] == b"\x1f\xff" for i in range(0, len(payload), 188))
            assert null_packets > 0, "static-slide DLNA stream needs padding"
            verify_video(payload)
    finally:
        process.terminate()
        process.wait(timeout=5)
