# Otto

Bring Claude Code into your Teams meetings and Slack huddles. Ask a question out loud and get an answer in your terminal, informed by the conversation, your code and the web.

> "Hey Otto, does the backfill retry failed rows?"

- **Answers during the meeting**, by voice or hotkey
- **Notes as you go**: decisions, action items and open questions, updated every 10 minutes
- **A summary at the end**, with speakers named from the call window where possible
- **A window with the live transcript**, where you can name speakers and end the meeting
- **Records calls by itself**, if you turn that on: a meeting starts and ends with the Slack huddle or Teams meeting
- **Past meetings at hand**: summaries in the menu bar, search across meetings, and a recap of what is still open
- **Private by design**: no bot joins the call, and recording and transcription happen on your Mac. Claude gets transcript text, never audio, and only when you ask, when notes are due, or when the meeting ends. See how that [compares with Granola and Jamie](docs/comparison.md)

## Install

Needs an Apple silicon Mac with macOS 14.4 or later, and [Claude Code](https://claude.com/claude-code) logged in.

```
brew install --cask dtanner/tap/otto
```

This installs `Otto.app` and the `otto` command, and starts downloading the [speech models](#speech-models). If Homebrew refuses to load the cask from an untrusted tap, run `brew trust dtanner/tap` and install again. To upgrade later: `brew update && brew upgrade --cask otto`.

### First-time setup

Do this once, before a real meeting:

1. Open Otto from Applications, so macOS asks its "downloaded from the Internet" question. A speech bubble appears in the menu bar: your [recent meetings](#the-meeting-window).
2. Trust the meetings folder, so Claude Code doesn't ask about every new meeting: run `mkdir -p ~/Meetings && cd ~/Meetings && claude`, accept, and quit. If you set [`meetingsDir`](#settings), trust that folder instead.
3. Run `otto start "setup"` and allow the [permissions](#permissions) macOS asks for. If the [speech models](#speech-models) are not there yet, it waits for them.
4. Say a few words, then type "end the meeting" to Claude. Your words should be in `transcript.txt` and a `summary.md` in the new folder under `~/Meetings`.
5. Optional: run `otto skill install` to add [`/otto`](#from-a-claude-session-you-already-have) and [`/otto-recall`](#past-meetings) to Claude Code.

### Speech models

Otto transcribes on your Mac with about 1 GB of speech models, in `~/Library/Application Support/FluidAudio/Models`. They are downloaded by whichever of these comes first, and only what is missing or damaged is downloaded:

- `brew install` and `brew upgrade`, which start the download in the background as their last step
- Opening Otto. The menu shows the progress, or **Download Speech Models** if it failed
- `otto download-models`, which shows the progress, also of a download that is running, and checks the models that are there
- Starting a meeting. Ctrl-C stops the download, and the next start goes on with it

A new version of Otto may need other models. Models it no longer uses stay, because other apps can share the folder. Otto 0.8 and earlier used `sortformer` (235 MB), which you can delete if no other app needs it.

### Permissions

All are in System Settings > Privacy & Security, granted to Otto, not to the terminal. [Automatic call recording](#record-calls-automatically) also needs Accessibility and Notifications for **Otto Menu**, the menu bar app, which macOS lists separately.

| Permission | Used for | Without it |
|---|---|---|
| Microphone | Your side | Capture does not start |
| Screen & System Audio Recording (System Audio Recording Only) | The call's side | No `Speaker N` lines, and a warning in `meetcap.log` |
| Accessibility | Names from the Slack huddle or Teams meeting window, and [telling the others](#tell-the-others) in a huddle | Speakers stay `Speaker N` until you name them, and you tell the others yourself |
| Notifications | Asking whether to end a meeting you may have forgotten, or to tell the others yourself | No reminders |

### Upgrading from Meeting Assistant

Otto was called Meeting Assistant, with a `meet` command, until version 0.6.0. `brew upgrade` moves an install to the new name, and the first run moves `~/.config/meeting-assistant` to `~/.config/otto`. Permissions carry over, because the app keeps its bundle ID. If **Start at Login** was on, check it is still on in the menu.

## Running a meeting

### Start

```
otto start "backfill plan"
```

This records into a new folder under `~/Meetings` and opens Claude in this terminal. The purpose is optional. `--model` overrides the default model; anything after `--` goes to `meetcap listen`. Only one meeting records at a time.

If the meeting is about one repo, run `otto start` inside it, or name the folder from anywhere: `otto start --folder ~/code/billing`, or a [saved folder](#saved-folders) by its name. Claude then runs in that folder as if you had opened it there, with its `CLAUDE.md`, skills, agents, MCP servers, hooks and permission rules, and takes questions about code to mean that folder. The meeting files still go to `~/Meetings`, and the model and auto mode are Otto's. If Claude Code has never been used in the folder, it first asks whether you trust it. Without a folder, Claude runs in the meeting's own folder and can read everything in `codeDirs`.

In a call, keep the Slack huddle or Teams meeting open in its own window, because speaker names are read from it.

While it records, the speech bubble in the menu bar is a red block with the time so far. Starting a meeting opens the menu bar app if it isn't running, and the [meeting window](#the-meeting-window) with the live transcript.

### Ask

- Press `ctrl+opt+o`, wait for the sound, and say what you want. A lower sound means nothing was heard
- Or say "Hey Otto, …". "Hey Otto" alone plays the same sound and takes the next thing you say
- Or type to Claude in the terminal

Claude answers in a few lines, from the last minutes of the transcript, its notes, the code and the web. It keeps `notes.md` up to date every 10 minutes, if anything was said.

To name a speaker, say "Hey Otto, that was Priya" (the last person who spoke on the call), or "the one who talked about the backfill is Priya".

Claude runs in Claude Code's auto mode: its own commands, the notes and web search run without asking, and the auto-mode classifier decides on everything else. It hears other people, and anyone near your microphone can say "Hey Otto". It is told to have you confirm by typing before anything others can see or that is hard to undo, but an action that a folder's permission rules allow runs without a prompt, so think twice about running a meeting in a folder that allows a lot.

### End

- Type "end the meeting" to Claude, or say "Hey Otto, end the meeting". Claude stops the recording and writes `summary.md` and `items.json`
- Quitting Claude while recording asks whether to end the meeting: Enter ends it and writes the summary, `n` keeps recording. Closing the terminal window ends it too
- **End Meeting…** in the menu bar, **End Meeting** in the meeting window, or `otto stop` from another terminal, ends the recording and waits for the summary. Leave the Claude session open until then

A meeting you started never ends by itself, but a notification offers **End meeting** and **Keep recording** when you may have forgotten one: 2 minutes after the Teams or Slack call ended, after 15 minutes without speech, and after 3 hours, then every hour.

### If Claude was closed

- `otto resume` reopens Claude while the meeting is still recording
- `otto finish` ends the meeting and has Claude write the summary, for example after **End meeting** in a notification
- `otto status` says whether a meeting is being recorded; `otto version` prints the version

### From a Claude session you already have

`/otto` attaches the Claude Code session you are in to a meeting, so it answers with everything it already knows. Install it once:

```
otto skill install
```

This links `/otto` and [`/otto-recall`](#past-meetings) into `~/.claude/skills` and offers to add two things to `~/.claude/settings.json`: permission rules, so the session doesn't stop at a prompt during a meeting or a recap, and a `SessionEnd` hook, which tells you if you close the session while its meeting is still recording. Claude Code labels that message "failed"; nothing went wrong. To remove it all, delete `~/.claude/skills/otto` and `~/.claude/skills/otto-recall`, the rules and the hook.

- `/otto` or `/otto purpose` starts recording, or joins the meeting already being recorded. The meeting files go to `~/Meetings` as usual, and the session stays in its own directory
- One session at a time answers and writes the notes and summary: the last one attached. The one before can still answer questions about the transcript when you type them, and quitting it doesn't affect the meeting
- If you quit the attached session, recording goes on. `otto resume` reopens that session and listens again at once (after a plain `claude --resume` it listens only once you type something), `/otto` attaches another, and `otto finish` ends the meeting and has that session write the summary
- After `/clear` in the attached session, type `/otto` again
- After the summary the session goes on as before

The session keeps its own model, permission mode, permissions and hooks, while it reads what other people say, so think twice in a session that may do a lot without asking. Asks and notes run with the session's whole context, which can cost more than a meeting session.

### From the menu bar

**Start Meeting** in the menu bar opens a terminal and starts a meeting there:

- **No Folder**, when it isn't about any one folder
- a saved folder, by its name
- a **Recent** folder: up to 8, from your past meetings and then from where you used Claude Code most in the last 30 days
- **Choose Folder…**, for any other. Tick **Keep in the Start Meeting menu** there to save it

Claude runs in the folder you pick, as with [`otto start --folder`](#start). A meeting started from the menu has no purpose typed in, so it is listed by the heading of its summary. For the Recent list, the menu reads `~/.claude/history.jsonl`, Claude Code's list of your prompts, and uses only the folder, session and time of each. Temporary folders and Claude's worktrees are left out.

#### Saved folders

**Remove Folder** takes one off the menu; the folder itself and its meetings stay. In a terminal, `otto folder add "Billing" ~/code/billing` and `otto folder remove "Billing"` do the same. They are in the [config file](#settings), which **Open Config File** opens:

```json
{
  "folders": [
    { "name": "Billing", "path": "~/code/billing" }
  ]
}
```

#### Another terminal

The menu opens Terminal, unless `terminal` in the config file says otherwise. It is a command and its arguments, in which `{script}` stands for the script to run, `{folder}` for the meeting's folder (the home folder if it has none) and `{name}` for its name. If the command fails, the meeting starts in Terminal.

| Terminal | `terminal` |
|---|---|
| iTerm | `["open", "-a", "iTerm", "{script}"]` |
| Montty, in a new tab | `["/Applications/Montty.app/Contents/MacOS/montty", "tab", "new", "--focus", "--name", "{name}", "--dir", "{folder}", "--", "{script}"]` |

Montty 0.6.5 and earlier open tabs only for a program running inside Montty.

### Record calls automatically

Turn on **Record Calls Automatically** in the menu bar, and a meeting starts when a Slack huddle or Teams meeting does and ends a few seconds after you leave it. It is off by default, and works while the menu bar app is running, so turn on **Start at Login** too. macOS asks to allow Otto Menu under Accessibility, which it needs to read the titles of the call apps' windows.

- No Claude session starts. Type [`/otto`](#from-a-claude-session-you-already-have) in one during the call to ask questions and get notes and a summary, or press **Summarize** in the [meeting window](#the-meeting-window) afterward
- The meeting is named after the channel, person or Teams meeting
- A meeting that is already recording when a call starts is left alone, and doesn't end with the call
- Calls that overlap are one meeting, which ends with the last of them
- If you end the meeting during a call, the rest of the call is not recorded
- If nothing was said, the meeting is deleted, unless a Claude session joined it or Otto may have been unable to hear the call, which a notification then says
- If the recording breaks off, a notification says so, and the rest of the call is not recorded
- There are no reminders to end it. Quitting the menu bar app or turning the setting off during a call doesn't stop the recording; it still ends with the call

A call is found by its window: the huddle window in Slack, the meeting window in Teams (in English). If a call app uses the mic for 30 seconds without one, a notification says that nothing is being recorded, and you can start a meeting yourself. Only the apps in [`callApps`](#settings) are watched.

### Tell the others

No bot joins the call, so nobody else can see that Otto is transcribing it. Otto can tell them. In a Slack huddle it posts this in the huddle's thread, under your name, once someone else is in the huddle:

> I'm using Otto to transcribe this call locally on my Mac. It doesn't save the audio, but the transcript might be sent to Claude or other AI tools. Let me know if you'd rather I didn't.

The menu bar app shows and explains this before the first one is sent. After that it is posted once in each huddle, also if you leave it and come back, whether you or Otto started the meeting. **Tell Others in Calls** in the menu, or `otto notice on` and `otto notice off`, turns it on and off, and [`callNoticeText`](#settings) changes the text, which should be plain, without emoji codes or lists. If you end the meeting while the others are still in the huddle, Otto posts "Transcription has been turned off."

- This informs people. It doesn't ask for or record their consent, and transcription doesn't wait for it. Whether you need consent, and getting it, is up to you
- In Teams, and when Otto can't post in Slack, a notification asks you to say it out loud
- The [meeting window](#the-meeting-window) says whether the others were told
- Say it out loud too if someone dialed in by phone, or is in the huddle from outside its channel: they may not see the thread
- Otto posts only in the huddle's own thread, never in the channel, and only if nothing is typed in the thread's message box. It opens the thread for that and closes it again. Slack has to be in English, with the huddle in its own window

## The meeting window

Every meeting has a window. It opens when a recording starts, without taking the keyboard from the app you are in. To keep it closed, set [`showMeetingWindow`](#settings) to `false`. **Active Meeting** in the menu bar opens it at any time. While a meeting window is open, Otto is also in the Dock and in Cmd-Tab.

While recording, it shows how long the meeting has been going, the transcript as it is written, the notes once there are any, and **End Meeting**. Closing it doesn't affect the recording. Click a speaker's name, such as "Speaker 2", to say who it is. People sharing a room show up in the call as one participant, so their lines keep the numbers, as in "Conf Room (Speaker 2)", until you name them.

Afterward it shows when the meeting began and ended, with the summary, the transcript and the notes on tabs. If the meeting has no summary, **Summarize** has Claude write one from the transcript, as `otto finish` does. After a meeting with a Claude session it appears once that session has had 3 minutes to write its own. It finds `claude` in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`; if yours is elsewhere, run `otto finish` in a terminal.

The terminal button starts a Claude session about the meeting, in your [terminal](#settings) and in a folder you pick as in **Start Meeting**. With **No Folder** it runs in the meetings folder, or in the meeting's own while recording. `otto session` does the same for the running meeting, or for the last one if none is running.

- **While recording,** the session joins the meeting as [`/otto`](#from-a-claude-session-you-already-have) does: it answers "Hey Otto", takes notes and writes the summary. If the meeting already has a session, the new one takes over
- **Afterward,** it is an ordinary session for follow-up work, with your usual model and permissions. It can read the meeting's files, and doesn't change them unless you ask

The trash button moves the meeting to the Trash, after asking. It is off while the meeting is recorded or its summary is being written, and for up to 15 minutes after the end if Claude hasn't written the summary. Recaps that quote the meeting, the status of its items in `.otto/items.json`, and Claude Code's [own record](#what-is-kept) of what Claude read are not deleted.

The menu bar lists the 10 most recent meetings. Pick one to open its window, which can copy the page or show its file in Finder. **Open Meetings Folder** has the older ones. A transcript is gone [after 7 days](#what-is-kept), and so is a meeting's place in the list if it has no summary by then.

Opening Otto from Applications starts the menu. If it is already running, that opens the menu on screen, which helps when a full menu bar hides the icon; while a meeting window is open, it brings that window to the front instead. Turn on **Start at Login** in it to keep it there. After an upgrade, quit it and open Otto again to get the new version. It runs separately from recording, so quitting it doesn't affect a meeting.

## Past meetings

Ask about past meetings in any Claude Code session with `/otto-recall`, installed by `otto skill install`:

- "/otto-recall I had a meeting with Dan yesterday, what did I say I'd do?"
- "/otto-recall what did we decide about the backfill?"
- "/otto-recall recap since monday", for a page of the open decisions, questions and action items, grouped and with duplicates merged. It opens in the browser and is kept in `recaps` in the meetings folder. To act on it, name the ids in the session: "make stories for a3f2c1 and b71c00"

The skill only reads meetings; it never starts a recording. Claude can also pick it up without the slash command when you ask about a past meeting.

It works through these `otto` commands, which you can run yourself. They read the meeting files with no Claude call, so they are quick and give the same answer every time:

| Command | Answers |
|---|---|
| `otto list --since monday --with Ted` | Which meetings, one line each, starting with the folder name |
| `otto search backfill --since 2w` | The lines that contain the words, from transcripts, summaries and notes, with the lines around them. `--in summary,notes` leaves transcripts out; `--regex` takes a pattern |
| `otto show billing-sync` | A meeting's summary and its items. The meeting is any part of its folder name or title, or `last` |
| `otto show billing-sync --transcript --from 19:34 --to 19:40` | Part of its transcript |
| `otto items --open --mine --since 3d` | Decisions, action items and open questions across meetings, each with a short id. `--owner Ted` and `--kind action` narrow it |
| `otto item a3f2c1 done` | Closes an item, so the next recap leaves it out. Also `dropped`, `ticket JIRA-123` and `open` |
| `otto reindex` | Gives meetings from before version 0.7.0 an `items.json` from their summary |

`list`, `search` and `items` take `--since` and `--until` (`today`, `yesterday`, `monday`, `3d`, `12h`, `2w`, `2026-12-15`), `--with NAME`, `--folder` (a saved folder's name, a path, or the folder's own name); `--json` works on those and on `show`, for other tools.

- Claude writes `items.json` next to `summary.md` at the end of a meeting. A meeting still being recorded is included from its notes
- `--mine` means the items whose owner is your `userName`. A first name matches the full name, and [`aliases`](#settings) in the config file add other names, such as "Teddy" for Ted
- Item statuses are kept in `.otto/items.json` in the meetings folder, on this Mac only
- Transcripts are [deleted after 7 days](#what-is-kept). Search then finds only summaries and notes, and says which meetings that applies to

## What is kept

`otto start` and `otto stop` delete the raw files of meetings older than 7 days (`retentionDays`): `transcript.txt`, `asks.txt` and `meetcap.log`, which repeats the transcript. They go even if the meeting never got a summary. `summary.md`, `items.json`, `notes.md` and `speakers.json` stay. To search transcripts further back, raise `retentionDays`. Only folders made by `otto start` are touched. Nothing is deleted between meetings, so after a long break old transcripts remain until the next start. To delete a whole meeting, use the trash button in [its window](#the-meeting-window).

Claude Code keeps its own record of each session under `~/.claude/projects`, including the transcript lines Claude read. With `/otto` they are part of the session you attached. The purge does not touch it; Claude Code deletes it after 30 days by default (`cleanupPeriodDays` in its settings, which applies to all your sessions).

## Settings

`~/.config/otto/config.json`. Every key is optional, and `"/Applications/Otto.app/Contents/MacOS/meetcap" config` prints the ones in effect.

| Key | Default | |
|---|---|---|
| `userName` | First name of the macOS account | Labels your lines in the transcript |
| `aliases` | `{}` | Other names of the same people, for `--with`, `--mine` and `--owner`: `{"Ted": ["Teddy"]}` |
| `wakePhrases` | `["Hey Otto"]` | Add the spelling you see in the transcript if yours is missed |
| `hotkey` | `"ctrl+opt+o"` | Modifiers and a key joined by `+` |
| `callApps` | Teams and Slack | Bundle IDs, helpers included |
| `callNotice` | Not set | Whether to [tell the others](#tell-the-others) in a call that it is transcribed. Until it is set, nothing is posted |
| `callNoticeText` | [This text](#tell-the-others) | What it says |
| `notesIntervalMinutes` | `10` | `0` turns notes ticks off |
| `callEndedReminderMinutes` | `2` | Ask to end the meeting this long after the call ended. `0` turns it off |
| `quietReminderMinutes` | `15` | Ask after this long without speech. `0` turns it off |
| `longMeetingReminderHours` | `3` | Ask after this long, then every hour. `0` turns it off |
| `meetingsDir` | `"~/Meetings"` | Where meetings are kept, read by `otto` and the menu bar app. A full path; `~` is your home folder. In `~/Documents` or another synced folder, iCloud or the sync app uploads the transcripts, and macOS may ask the first time Otto opens it. Existing meetings are not moved |
| `retentionDays` | `7` | Days to keep raw files |
| `defaultModel` | `"claude-opus-5-5"` | Model of the meeting session |
| `codeDirs` | `["~/code"]` | Folders Claude may read without asking. A `CLAUDE.md` directly in one of them is loaded at the start |
| `folders` | `[]` | [Saved folders](#saved-folders) in the Start Meeting menu |
| `terminal` | `["open", "-a", "Terminal", "{script}"]` | How the menu [opens a terminal](#another-terminal) |
| `showMeetingWindow` | `true` | Open the [meeting window](#the-meeting-window) when a recording starts |
| `micChannel` | `1` | The input your mic is on, for an audio interface with several |

## Troubleshooting

`meetcap.log` in the meeting folder is the first place to look. `meetcap` below means the recording program inside the app: `"/Applications/Otto.app/Contents/MacOS/meetcap"`, or `"meetcap/dist/Otto.app/Contents/MacOS/meetcap"` when built from source.

- **"macOS does not let Otto record into a cloud-synced folder".** Dropbox, Google Drive, OneDrive and iCloud Drive folders are protected, and macOS refuses before Otto can ask for access. Set [`meetingsDir`](#settings) to a folder outside them
- **No `Speaker N` lines.** Check the system audio permission. If it is granted, run `meetcap processes` during the call and check that the app playing audio is in `callApps`
- **None of your own lines.** Check that you are not muted in the Slack huddle; the log says when Otto found you muted. Check the default input device in System Settings > Sound. If the Mac switches audio devices mid-meeting, the mic restarts by itself within a few seconds and the log says so
- **Your lines repeat what others said.** Echo cancellation is not working with this mic and speakers. From a checkout, `just echo-check` measures it; please open an issue with its output
- **Speakers have no names.** Keep the huddle or meeting open in its own window. Names need several turns of speech before they are written. Teams names are read only when Teams is in English
- **All call lines say `Call:`.** The model that tells speakers apart (190 MB) was not there in time; `meetcap.log` says why. After 90 seconds the meeting is recorded without it while the download goes on. Later meetings have speakers once a download has finished; one that is cut off by the end of a meeting starts over. If the log says that the model does not load, run `otto download-models`, which downloads a damaged one again
- **Two people share a number.** Diarization holds at most 8 speakers on the call, and can take two similar voices for one
- **macOS keeps asking for a permission that is already on.** The entry was saved for a differently signed build, and switching it off and on does not replace it. For Accessibility, run `tccutil reset Accessibility com.dantanner.meetcap`, then start again and allow it
- **A call was not recorded automatically.** The line under **Record Calls Automatically** in the menu says why, if Otto noticed the call. `meetcap calls --watch 60` during a call shows what it sees; your terminal needs the Accessibility permission for that
- **The hotkey does nothing.** While you are muted in a Slack huddle it only plays a sound. Another app may own it; pick a different `hotkey`
- **No reminders.** Turn on Otto in System Settings > Notifications; choose the persistent style there to keep them on screen. A Focus, or sharing your screen, can hide them
- **`otto stop` finds no summary.** The Claude session was closed or is waiting at a prompt. Once it is closed, `otto finish` writes the summary from the transcript
- **A second `otto start` refuses.** Only one meeting starts at a time, also while the first start is still downloading the speech models

## How it works

### Call audio

`meetcap listen` transcribes two streams into one `transcript.txt`:

- Lines with your `userName` from the microphone
- `Speaker 1:`, `Speaker 2:`, … lines from Teams and Slack, captured with a Core Audio process tap (macOS 14.4+) and split by speaker with on-device diarization (Nemotron 3, up to 8 speakers). No virtual audio device and no change to the output device are needed. `--no-diarize` labels all call lines `Call:` instead

The first run asks to allow Otto under System Settings > Privacy & Security > Screen & System Audio Recording (System Audio Recording Only). Without it the tap hears silence, and meetcap logs a warning when a tapped app is playing but nothing comes through.

Speaker names come from the Slack huddle or Teams meeting window: while someone talks, the app highlights their tile, and meetcap matches that to `Speaker N` and writes the name to `speakers.json` next to the transcript. This needs the Accessibility permission. `--no-names` turns it off; `meetcap huddle --watch 15` shows what meetcap can read.

`meetcap processes` lists every app Core Audio sees as an audio client, with bundle IDs. Use it to check the IDs on a new machine or a new build of Teams, and pass them with `--call-apps` (a bundle ID also matches its helpers, such as `com.tinyspeck.slackmacgap.helper`).

You don't need headphones. Echo cancellation removes the call from the mic signal before transcription, and keeps your voice when you talk over it. It is the canceller from [WebRTC](https://webrtc.org), inside Otto, and compares the mic with the tapped call audio. So it removes only the call, not other sound the Mac plays, and a recording of the mic alone (`--sources mic`) has none. `--no-echo-cancel` turns it off.

While you are muted in a Slack huddle, your mic is not transcribed, and neither the wake phrase nor the hotkey works. Otto reads this from the huddle's mute button, so it needs the Accessibility permission and Slack in English. When it can't read the button for 10 seconds, or another call app uses the mic too, it transcribes the mic. The mute button of Teams is not followed yet.

As a backstop, meetcap also drops a mic line when most of its words match call speech from the same moment (`--keep-bleed` turns this off).

### Events

While the mic is captured, `meetcap listen` writes one JSON line per event to `asks.txt` next to the transcript: an `ask` for each hotkey press or wake phrase, a `notes` tick every 10 minutes if anything was said, and a `stop` at the end. The Claude session watches that file with `otto watch` and reads the transcript with `otto tail` only when an event comes.

### Fallback: BlackHole

If the process tap does not work (an older macOS, or a Teams build whose audio comes from a process the tap cannot see), route call audio through [BlackHole](https://github.com/ExistentialAudio/BlackHole) instead:

1. Install BlackHole 2ch (`brew install blackhole-2ch`).
2. In Audio MIDI Setup, create a Multi-Output Device with your headphones or speakers plus BlackHole 2ch, and pick it as the call app's speaker (or the system output).
3. Capture BlackHole 2ch as the call stream. meetcap does not read an input device other than the default mic yet; adding a `--call-device` option is the work this fallback needs.

Drawbacks: the Multi-Output Device disables the system volume keys, and every app routed to it is captured, not only the call.

## Development

### From source

Needs Xcode with Swift 6.2 or later and Python 3.

```
meetcap/scripts/build-app.sh
mkdir -p ~/.local/bin && ln -s "$PWD/otto/otto" ~/.local/bin/otto
```

The second line needs `~/.local/bin` on your PATH. The build script signs with your Developer ID or Apple Development certificate, or the identity in `MEETCAP_SIGN_IDENTITY`. With none of them it signs ad-hoc, and macOS asks for every permission again after each build.

`just check` runs the tests, SwiftLint and a build, the same as CI. `just install-hooks` runs it before every commit.

### Running a local build

A checkout and an installed release can sit side by side. Each `otto` starts the app it belongs to, so run the one in the checkout through `just`:

```
just run "trying a change"
just stop             # from another terminal
just otto status      # any other otto command
```

`just run` builds, then runs `otto/otto start` with its meetings in `Meetings/` in the checkout, which git ignores, or in `/tmp/otto-meetings` if the checkout is in a cloud-synced folder such as Dropbox. `just clean` removes the build output and `just clean-meetings` those meetings.

Plain `otto` is the installed release (`which otto` shows which copy that is). `otto/otto`, its prompts and the skills are used as they are, so only Swift changes need `just build`. Don't build while a local build is recording, since it replaces the app. A menu bar app running from the checkout is restarted by the build. After `just run` or `just fake-call` it shows only the test meetings; `just build` puts it back on the real ones.

- Both copies share `~/.config/otto/config.json` and its meetings folder, so only one can record at a time. `just run`, `just stop` and `just otto` keep test meetings apart by setting `MEET_ROOT`, an absolute path that wins over `meetingsDir`. Set it yourself before starting `claude` to try `/otto`. Don't record with both at once: they would compete for the hotkey
- Local builds share the release's permissions only when signed with the same team's Developer ID certificate, which the build script prefers. With another certificate, macOS treats them as a different app and may ask again when you switch
- To see the meeting window with several speakers, run `just fake-call`. It plays a call with three voices for about a minute and records it, without a Claude session. `--times 3` plays it longer, and `--keep` goes on recording until you end the meeting
- To check echo cancellation on your mic and speakers, run `just echo-check` in a quiet room. It plays a fake call twice, for about a minute and a half in all, and shows how much of it ends up in your lines with and without cancellation. With `--voice` it also asks you to read five lines over each call, about 2 and a half minutes. The result holds only device names and numbers. Start with the mic, output and volume you use for calls
- To test the transcription alone, without a microphone or Claude: `swift run --package-path meetcap meetcap listen --input <audio file> --out /tmp/transcript.txt`

### Releasing

A version tag makes GitHub Actions build, sign and notarize a DMG, publish the GitHub release and update the cask in [dtanner/homebrew-tap](https://github.com/dtanner/homebrew-tap). Only admins can push version tags. There are two ways to push one:

- **From the Mac:** `just bump` (next patch) or `just bump 0.2.0`, from an up-to-date `main`. It runs `just check`, drafts release notes with Claude, asks before publishing, then pushes the version commit and tag.
- **From the GitHub website, on a phone too:** see below. It needs no Mac and no GitHub app.

#### Releasing from the GitHub website

1. Open [Prepare release](https://github.com/dtanner/otto/actions/workflows/prepare-release.yml), click **Run workflow**, leave the version empty for the next patch or type one like `0.9.0`, and click the green **Run workflow**. On a phone, if the button is missing, use Safari's "Request Desktop Website".
2. Within a minute it opens a "Version X.Y.Z" PR, listed under [Pull requests](https://github.com/dtanner/otto/pulls). It changes only the version in `Info.plist`.
3. On the PR, click **Approve workflows to run** to start CI. It waits for approval because a bot opened the PR.
4. Edit the PR's description: it becomes the release notes. GitHub drafts it from the PRs merged since the last release. A PR labelled `internal` is left out.
5. When CI passes, **Squash and merge**.
6. Open [Tag release](https://github.com/dtanner/otto/actions/workflows/tag-release.yml), open the run the merge started, click **Review deployments**, tick `release-tag` and click **Approve and deploy**. It tags the merge with the description as the notes.
7. The tag starts [Release](https://github.com/dtanner/otto/actions/workflows/release.yml), which takes 10 to 15 minutes. Then the release is on the [Releases](https://github.com/dtanner/otto/releases) page and `brew upgrade` finds it.

To call it off before step 6, close the PR and delete its branch. A merged PR whose Tag release run you never approve releases nothing: the run expires after 30 days, and `main` is left with the new version in `Info.plist`, so the next release has to be a later version.

If a release fails for a reason outside the code, use "Re-run failed jobs" on GitHub; otherwise fix it and release again.

The release secrets are in GitHub environments: `release` holds the signing and notarizing secrets (set by `release/setup-secrets.sh`), and `release-tag` the deploy key that pushes tags (set by `release/setup-phone-releases.sh`). Run `release/setup-secrets.sh` in a terminal: it asks for passwords.

## License

Otto is [MIT](LICENSE). The app also contains the code below; their licenses are in `Otto.app/Contents/Resources/licenses`.

| | License |
|---|---|
| [WebRTC](https://webrtc.org)'s echo canceller, from [webrtc-audio-processing](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing), copied into `meetcap/Sources/CEchoCanceller/upstream` | BSD 3-clause, with a patent grant |
| [Abseil](https://abseil.io), copied with it | Apache 2.0 |
| [FluidAudio](https://github.com/FluidInference/FluidAudio) | Apache 2.0 |
| [swift-markdown](https://github.com/swiftlang/swift-markdown) | Apache 2.0 |
| [swift-cmark](https://github.com/swiftlang/swift-cmark) | BSD 2-clause and others |
