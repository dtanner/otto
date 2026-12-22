#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
# ABOUTME: Records a meeting in which a fake call with three voices plays, to see the menu bar app and meeting window work.
# ABOUTME: There is no Claude session in it. Run it with `just fake-call`, which keeps it apart from real meetings.
import argparse
import importlib.machinery
import importlib.util
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CALL = ROOT / "samples/conversation.wav"
# The last words are transcribed a few seconds after they are said.
TAIL = 6


def load_otto():
    """The `otto` command of this checkout, as a module. It has no .py ending, so `import` can't find it."""
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("otto_command", str(ROOT.parent / "otto/otto"))
    otto = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(otto)
    return otto


def main():
    p = argparse.ArgumentParser(prog="just fake-call", description="Plays a fake call through the speakers and records it as a meeting.")
    p.add_argument("--times", type=int, default=1, help="how often to play the call, which takes about 55 s")
    p.add_argument("--keep", action="store_true", help="keep recording after the call, to end the meeting yourself")
    args = p.parse_args()

    otto = load_otto()
    otto.check_can_start()
    if not CALL.exists():
        subprocess.run([ROOT / "scripts/render-conversation.py"], check=True)
    config = otto.load_config()
    capture = ["--call-apps", "afplay", "--speaker", config["userName"], "--no-triggers"]
    folder, _ = otto.begin(argparse.Namespace(purpose="Fake call", model=None, meetcap_args=capture), config, None)
    try:
        for _ in range(args.times):
            if otto.capture_running(folder):
                subprocess.run(["afplay", CALL], check=True)
        time.sleep(TAIL)
    except KeyboardInterrupt:
        print()
    finally:
        # The meeting may have been ended from its window.
        if not args.keep and otto.capture_running(folder):
            otto.stop_capture(folder)
    print(f"meeting: {folder}")


if __name__ == "__main__":
    main()
