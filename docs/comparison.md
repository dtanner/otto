# Otto, Granola and Jamie

All three take notes on calls by listening to your computer's audio, so no bot joins the call. The main difference is where a meeting goes: Otto transcribes it on your Mac and keeps the files there, while Granola and Jamie are cloud services.

Checked on December 24, 2026, against each company's own pages, listed under [Sources](#sources). We make Otto and have not used the other two. If something is wrong or out of date, please open an issue.

## Privacy

| | Otto | Granola | Jamie |
|---|---|---|---|
| Where speech becomes text | On your Mac | In the cloud, by providers such as Deepgram and AssemblyAI | In the cloud, by a provider in Europe |
| Audio | Not saved | Not stored on Mac and Windows. Cached temporarily on phones | Not stored, except a few seconds per speaker if Speaker Clips is on |
| Where transcripts and notes are | In a folder on your Mac | On AWS servers in the US | On servers in Europe |
| How long they are kept | Transcripts for 7 days by default, then [deleted when you next start or stop a meeting](../README.md#what-is-kept). Summaries and notes until you delete them. Claude Code keeps what Claude read for 30 days by default | Indefinitely by default. Transcripts can be deleted automatically | Until you delete them or close the account. Workspace admins can set rules |
| Which AI reads the transcript | Claude, through your own Claude Code, and only in meetings where you use it | Providers such as OpenAI and Anthropic | See the subprocessors in its trust center |
| Training AI models | Otto collects nothing. What Claude gets falls under your [Claude plan and settings](https://code.claude.com/docs/en/data-usage) | Anonymized data, by default on Basic and Business, with an opt-out. Off by default on Enterprise | Never, on any plan |
| Telling the others in the call | Can post a chat message in Slack huddles. In Teams it reminds you to say it | Can post a chat message in Zoom, Teams and Slack huddles, and show a badge on your video | Can post a chat message in Teams, Zoom and Google Meet. Off by default |
| Certifications | None | SOC 2 Type II | ISO 27001, SOC 2 Type II |
| Source code | [Open](https://github.com/dtanner/otto), MIT license | Not published, as far as we found | Not published, as far as we found |

**Otto is not fully local when Claude is used.** Claude gets transcript text, never audio, when you ask something, when notes are due, and when the summary is written. That text goes to Anthropic. A meeting that was recorded automatically stays on your Mac until you bring Claude in.

## Features

| | Otto | Granola | Jamie |
|---|---|---|---|
| Runs on | Macs with Apple silicon | Mac, Windows, iPhone, Android, Apple Watch | Mac, Windows, iPhone, Android, web |
| Asking during a call | By voice, hotkey or typing | Typing | Typing |
| Starts by itself | Optional, when a Slack huddle or Teams meeting starts | No. You open a note or click a notification | Optional. By default only for calls on your calendar |
| Names speakers | From the Slack or Teams window, or by hand | In Google Meet, Zoom and Teams | Yes |
| Use with Claude | Built on Claude Code, so answers can draw on your code, files and the web | Through MCP | Through MCP, on Pro and above |
| Price | Free. Needs Claude Code | Free with 30 days of history. Business is $14 per user a month | Free for 10 notes a month. Plus is $24 a month billed yearly, or $29 monthly |

## Which one fits

- **Otto:** you use a Mac and Claude Code, your calls are in Slack or Teams, and you want transcription on your own machine or answers that know your code.
- **Granola:** you want an app that works on most devices, or notes shared with a team.
- **Jamie:** you want a hosted service that stores transcripts in Europe and doesn't train on them.

## Sources

- **Granola:** [security](https://www.granola.ai/security), [subprocessors](https://trust.granola.ai/subprocessors), [model training](https://docs.granola.ai/help-center/consent-security-privacy/model-training.md), [transcription](https://docs.granola.ai/help-center/taking-notes/transcription.md), [notice in calls](https://docs.granola.ai/help-center/consent-security-privacy/transparency-solutions/for-individuals/zoom.md), [pricing](https://www.granola.ai/pricing)
- **Jamie:** [security](https://www.meetjamie.ai/security), [privacy policy](https://www.meetjamie.ai/privacy-policy), [trust center](https://trust.meetjamie.ai), [notice in calls](https://docs.meetjamie.ai/getting-started/meeting-chat-compliance-notice.md), [automatic start](https://docs.meetjamie.ai/getting-started/auto-start-recording.md), [mobile app](https://docs.meetjamie.ai/getting-started/mobile-app.md), [pricing](https://www.meetjamie.ai/pricing)
