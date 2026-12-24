# Otto

Otto records meetings on this Mac, transcribes them, and lets a Claude session answer questions about them.

## Language

**Call**:
A Slack huddle or Teams meeting, as the call app sees it. It exists whether or not Otto records it.
_Avoid_: huddle (for both apps), conference

**Call app**:
An app whose calls Otto knows how to record and watch, listed in `callApps`.

**Meeting**:
One recording by Otto, kept in its own folder under the meetings folder, with its transcript, notes and summary.
_Avoid_: session, recording (as a noun)

**Active meeting**:
The meeting being recorded now. There is at most one.
_Avoid_: current meeting, live meeting

**Automatic call recording**:
The menu bar setting that starts a meeting when a call starts and ends it when that call ends.
_Avoid_: auto mode (Claude Code's permission mode has that name)

**Automatic meeting**:
A meeting that automatic call recording started, as opposed to one the user started. It lasts while any call is going, so overlapping calls share one.

**Meeting window**:
The window for one meeting: its live transcript while it records, and its transcript, summary and notes afterward.
_Avoid_: summary window, transcript popup

**Follow-up session**:
A Claude session about a meeting that is over, started from its meeting window. It works with the meeting's files, and doesn't take part in the meeting or write its summary.

**Notice**:
A message that tells the others in a call that Otto is transcribing it, so that they can object. It informs them, and doesn't ask for or record their consent.
_Avoid_: consent, disclaimer
