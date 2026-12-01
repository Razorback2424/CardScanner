#!/usr/bin/env python3
"""Record a short live simulator preview; no claim of device frame timing."""
import argparse
from pathlib import Path
import signal
import subprocess
import time

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", required=True)
    parser.add_argument("--display", required=True)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--seconds", type=float, default=8)
    args = parser.parse_args()
    if not 4 <= args.seconds <= 60:
        parser.error("seconds must be in [4, 60]")
    args.output.parent.mkdir(parents=True, exist_ok=True)
    if args.output.exists():
        raise FileExistsError(args.output)
    cmd = ["xcrun", "simctl", "io", args.device, "recordVideo", "--codec=h264",
           "--display=" + args.display, str(args.output)]
    with subprocess.Popen(cmd) as proc:
        try:
            time.sleep(args.seconds)
            if proc.poll() is not None:
                raise RuntimeError(f"Recorder exited early: {proc.returncode}")
            proc.send_signal(signal.SIGINT)
            status = proc.wait(timeout=20)
            if status not in (0, -signal.SIGINT, 130):
                raise RuntimeError(f"Recorder failed: {status}")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
    if args.output.stat().st_size <= 10000:
        raise RuntimeError("Recording missing or too small")
    with args.output.open("rb") as f:
        if f.read(12)[4:8] != b"ftyp":
            raise RuntimeError("Recording is not an MP4 container")
    print(f"Captured motion preview: {args.output} ({args.output.stat().st_size} bytes)")

if __name__ == "__main__":
    main()
