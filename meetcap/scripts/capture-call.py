#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
# ABOUTME: Walks you through a real Slack huddle or Teams meeting and records how the app's windows and mic use change.
# ABOUTME: The result shows what Otto can watch to tell that a call started, ended or was muted. No audio is recorded.
"""Usage: capture-call.py slack|teams

Before you run it:
  - Open the app. You can do this alone: start a huddle in a channel or DM with yourself, or "Meet now" in Teams.
    A second person makes the join and leave steps possible; skip those steps without one.
  - Show a channel or chat with nothing private in it. The recording has the text of the app's windows, including
    messages and names. It goes to ~/otto-captures, readable only by you. Never commit it.
  - Your terminal app needs the Accessibility permission. macOS asks the first time; allow it and run this again.

While it runs, each step says one thing to do. Do it in the call app, wait about 3 seconds, then come back and press
Enter. Type s and Enter to skip a step you can't do, or q and Enter to finish early. If something surprising happens,
type a note instead and press Enter; it is saved with the step."""
import datetime as dt
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

MEETCAP = Path("/Applications/Otto.app/Contents/MacOS/meetcap")
BUNDLES = {"slack": "com.tinyspeck.slackmacgap", "teams": "com.microsoft.teams2"}
STEPS = {
    "slack": [
        ("before", "Be in Slack, not in a huddle, with no huddle window open."),
        ("joined", "Start or join a huddle, unmuted, with its own window open."),
        ("muted", "Mute yourself with the huddle's mic button."),
        ("unmuted", "Unmute yourself."),
        ("minimized", "Minimize the huddle window. Stay in the huddle."),
        ("restored", "Bring the huddle window back."),
        ("closed", "Close the huddle window with its red button. Stay in the huddle, if Slack lets you."),
        ("muted-closed", "Still with no huddle window, mute yourself from the main Slack window."),
        ("reopened", "Unmute, and open the huddle window again."),
        ("sharing", "Share your screen in the huddle."),
        ("not-sharing", "Stop sharing."),
        ("someone-joined", "Have someone else join."),
        ("someone-left", "Have them leave."),
        ("left", "Leave the huddle."),
    ],
    "teams": [
        ("before", "Be in Teams, not in a meeting."),
        ("pre-join", "Open a meeting, but stop at the screen before joining, where you pick mic and camera."),
        ("joined", "Join the meeting, unmuted."),
        ("muted", "Mute yourself with the meeting's mic button."),
        ("unmuted", "Unmute yourself."),
        ("compact", "Click the main Teams window and open a chat, so the meeting shrinks to its small window."),
        ("muted-compact", "Mute yourself from the small window."),
        ("restored", "Unmute, and go back to the full meeting window."),
        ("minimized", "Minimize the meeting window. Stay in the meeting."),
        ("reopened", "Bring the meeting window back."),
        ("sharing", "Share your screen."),
        ("not-sharing", "Stop sharing."),
        ("someone-joined", "Have someone else join."),
        ("someone-left", "Have them leave."),
        ("left", "Leave the meeting."),
    ],
}


def now():
    return f"{dt.datetime.now():%H:%M:%S.%f}"[:-3]


def audio_state(bundle):
    """What each audio process of the app is doing, from `meetcap processes`."""
    out = subprocess.run([MEETCAP, "processes"], capture_output=True, text=True).stdout
    rows = [line.split("\t") for line in out.splitlines()]
    return sorted("\t".join(r) for r in rows if len(r) == 4 and r[1].startswith(bundle))


def watch_audio(bundle, path, stop):
    """Logs the app's audio processes whenever one starts or stops using the mic or speakers."""
    last = None
    while not stop.wait(0.25):
        state = audio_state(bundle)
        if state != last:
            with open(path, "a") as f:
                f.write(f"{now()}\n" + "".join(f"  {line}\n" for line in state or ["(no audio process)"]))
            last = state


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in STEPS:
        sys.exit(__doc__)
    app = sys.argv[1]
    bundle = BUNDLES[app]
    if not MEETCAP.exists():
        sys.exit(f"{MEETCAP} is missing; install Otto first")
    print(__doc__.split("\n\n", 1)[1], "\n")
    input("Press Enter when you are ready, or Ctrl-C to stop. ")

    os.umask(0o077)
    out = Path.home() / "otto-captures" / f"{app}-{dt.datetime.now():%Y-%m-%d-%H%M%S}"
    out.mkdir(parents=True)
    stop = threading.Event()
    audio = threading.Thread(target=watch_audio, args=(bundle, out / "audio.txt", stop))
    audio.start()
    with open(out / "watch.log", "w") as log:
        watch = subprocess.Popen([MEETCAP, "ax-dump", out / "watch", "--app", bundle, "--watch", "7200"],
                                 stdout=log, stderr=log)
    try:
        # One reader for the whole run: each one that ends switches the app's Accessibility tree off for the others.
        print("Reading the windows for 10 seconds...")
        time.sleep(10)
        if watch.poll() is not None:
            print((out / "watch.log").read_text())
            sys.exit("Fix that and run this again.")
        for number, (name, what) in enumerate(STEPS[app], 1):
            asked = now()
            answer = input(f"\n[{number}/{len(STEPS[app])}] {what}\n  Enter when done, s to skip, q to finish: ").strip()
            if answer.lower() == "q":
                break
            skipped = answer.lower() == "s"
            with open(out / "steps.txt", "a") as f:
                f.write(f"{number:02}-{name}\tasked {asked}\t{'skipped' if skipped else 'done ' + now()}\t"
                        f"{'' if skipped else answer}\n")
            if watch.poll() is not None:
                print(f"  the change log stopped early (see {out}/watch.log); the mic is still logged, so go on")
    except (KeyboardInterrupt, EOFError):
        print("\nstopped early; what was recorded is kept")
    finally:
        stop.set()
        audio.join()
        if watch.poll() is None:
            watch.terminate()
            watch.wait()
    print(f"\nSaved in {out}\nTell Claude that path. If {app.capitalize()} feels slow afterward, quit and reopen it.")


if __name__ == "__main__":
    main()
