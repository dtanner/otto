"""Past meetings: otto list, search, show, items, item, recap and reindex."""
import contextlib
import io
import json
import os
import tempfile
import types
import unittest
import unittest.mock
from datetime import datetime, timedelta
from pathlib import Path

OTTO = Path(__file__).resolve().parent.parent / "otto"

SUMMARY = """# Billing: backfill plan

## Participants
- Dan
- Ted

## Decisions
- Backfill from March.
- None of the old jobs stay.

## Action items
- **Ted:** Write the backfill script, due 2026-12-18.
  - Start with the invoices table.
- Dan: review the rollback plan
- [x] Ask finance for the numbers (Priya)
- Book a room — owner: Unassigned

## Open questions
- Do we need a rollback?

Some closing words that are not an item.
"""


class QueryTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        module = types.ModuleType("otto")
        module.__file__ = str(OTTO)
        exec(compile(OTTO.read_text(), str(OTTO), "exec"), module.__dict__)
        module.ROOT = self.base / "Meetings"
        self.config = {"userName": "Dan", "aliases": {"Ted": ["Theodore"]}, "codeDirs": [], "retentionDays": 7,
                       "folders": [{"name": "Billing", "path": str(self.base / "code/billing")}]}
        module.load_config = lambda *_: self.config
        self.m = module
        self.now = datetime.now().replace(second=0, microsecond=0)

    def meeting(self, when, slug, files=None, **meeting):
        folder = self.m.ROOT / f"{when:%Y-%m-%d-%H%M}-{slug}"
        folder.mkdir(parents=True)
        (folder / "meeting.json").write_text(json.dumps({"purpose": slug, "model": "m", **meeting}))
        for name, text in (files or {}).items():
            (folder / name).write_text(text if isinstance(text, str) else json.dumps(text))
        return folder

    def run_otto(self, *argv):
        with unittest.mock.patch("sys.argv", ["otto", *argv]), contextlib.redirect_stdout(io.StringIO()) as out:
            self.m.main()
        return out.getvalue()

    def json(self, *argv):
        return json.loads(self.run_otto(*argv, "--json"))

    def test_times(self):
        moment, now = self.m.moment, datetime.now()
        midnight = datetime.combine(now.date(), datetime.min.time())
        self.assertEqual(moment("today"), midnight)
        self.assertEqual(moment("yesterday"), midnight - timedelta(days=1))
        self.assertEqual(moment("yesterday", end=True), midnight)
        monday = moment("mon")
        self.assertEqual((monday.weekday(), monday <= midnight, midnight - monday < timedelta(days=7)), (0, True, True))
        self.assertAlmostEqual((now - moment("3d")).total_seconds(), 3 * 86400, delta=5)
        self.assertEqual(moment("2026-12-15", end=True), datetime(2026, 12, 16))
        self.assertEqual(moment("2026-12-15T09:30", end=True), datetime(2026, 12, 15, 9, 30))
        with self.assertRaises(SystemExit):
            moment("someday")

    def test_items_from_markdown(self):
        items = self.m.parse_items(SUMMARY)
        self.assertEqual([(i["kind"], i["owner"], i["text"]) for i in items], [
            ("decision", None, "Backfill from March."),
            ("action", "Ted", "Write the backfill script, due 2026-12-18. Start with the invoices table."),
            ("action", "Dan", "review the rollback plan"),
            ("action", "Priya", "Ask finance for the numbers"),
            ("action", None, "Book a room"),
            ("question", None, "Do we need a rollback?"),
        ])
        self.assertEqual(items[1]["due"], "2026-12-18")
        self.assertEqual(items[3]["status"], "done")
        self.assertEqual(self.m.parse_items("# Notes\n\n## Decisions\n\n## Action items\n"), [])

    def test_list(self):
        old = self.meeting(self.now - timedelta(days=10), "old", {"summary.md": SUMMARY})
        new = self.meeting(self.now - timedelta(hours=2), "new", {"speakers.json": {
            "participants": ["Dan Tanner", "Theodore Naleid"], "speakers": {"Speaker 1": {"name": "Priya"}}}},
            codeDir=str(self.base / "code/billing"))
        meetings = self.json("list")["meetings"]
        self.assertEqual([m["id"] for m in meetings], [old.name, new.name])
        self.assertEqual(meetings[0]["title"], "Billing: backfill plan")
        self.assertEqual(meetings[1]["participants"], ["Dan Tanner", "Theodore Naleid", "Priya"])
        self.assertFalse(meetings[1]["summary"])
        self.assertEqual([m["id"] for m in self.json("list", "--since", "3d")["meetings"]], [new.name])
        self.assertEqual([m["id"] for m in self.json("list", "--until", "3d")["meetings"]], [old.name])
        # An alias and a first name both find the full name.
        self.assertEqual([m["id"] for m in self.json("list", "--with", "Ted")["meetings"]], [new.name])
        self.assertEqual([m["id"] for m in self.json("list", "--with", "priya", "--with", "dan")["meetings"]], [new.name])
        for folder in ("Billing", "billing", str(self.base / "code/billing")):
            self.assertEqual([m["id"] for m in self.json("list", "--folder", folder)["meetings"]], [new.name], folder)
        self.assertIn("(no meetings)", self.run_otto("list", "--with", "Nobody"))

    def test_meeting_json_gets_its_end(self):
        folder = self.meeting(self.now, "x", {"speakers.json": {"speakers": {"Speaker 1": {"name": "Ana"}}}})
        self.assertTrue(self.m.record_end(folder, self.config))
        saved = json.loads((folder / "meeting.json").read_text())
        self.assertEqual(saved["participants"], ["Dan", "Ana"])
        self.assertIn("ended", saved)
        self.assertFalse(self.m.record_end(folder, self.config))

    def test_items_and_status(self):
        summary_only = self.meeting(self.now - timedelta(days=1), "billing", {"summary.md": SUMMARY})
        written = self.meeting(self.now - timedelta(hours=3), "written", {"summary.md": SUMMARY, "items.json": {"items": [
            {"kind": "action", "text": "Ship it", "owner": "Theodore", "due": None, "at": "10:01:02"},
            {"kind": "questions", "text": "Why?", "owner": None},
            {"kind": "joke", "text": "dropped"}]}})
        broken = self.meeting(self.now - timedelta(hours=2), "broken", {"summary.md": SUMMARY, "items.json": "{ nope"})
        live = self.meeting(self.now - timedelta(minutes=30), "live", {"notes.md": "## Action items\n- Dan: call Ted\n"})
        (live / "meetcap.pid").write_text(str(os.getpid()))

        with contextlib.redirect_stderr(io.StringIO()) as err:
            items = self.json("items")["items"]
        self.assertIn("items.json can't be read", err.getvalue())
        by_meeting = {}
        for item in items:
            by_meeting.setdefault(item["meeting"], []).append(item)
        self.assertEqual(len(by_meeting[summary_only.name]), 6)
        self.assertEqual([(i["kind"], i["text"], i["at"]) for i in by_meeting[written.name]],
                         [("action", "Ship it", "10:01:02"), ("question", "Why?", None)])
        self.assertEqual(by_meeting[broken.name][0]["source"], "summary.md")
        self.assertEqual([(i["text"], i["inProgress"], i["source"]) for i in by_meeting[live.name]],
                         [("call Ted", True, "notes.md")])

        def texts(*argv):
            with contextlib.redirect_stderr(io.StringIO()):
                return [i["text"] for i in self.json("items", "--since", "2d", *argv)["items"]]

        # Mine is the user's name; Ted is Theodore by the aliases.
        self.assertEqual(texts("--mine", "--kind", "action"), ["review the rollback plan"] * 2 + ["call Ted"])
        backfill = "Write the backfill script, due 2026-12-18. Start with the invoices table."
        self.assertEqual(texts("--owner", "Ted", "--open"), [backfill, "Ship it", backfill])
        self.assertEqual(texts("--kind", "question,decision", "--since", "4h"),
                         ["Why?", "Backfill from March.", "Do we need a rollback?"])

        # Ids are stable, and a status set by id survives a rewrite of the same item.
        ship = by_meeting[written.name][0]["id"]
        self.assertEqual(ship, self.m.item_id(written.name, "action", "ship  it!"))
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertIn("ticket BILL-1: Ship it", self.run_otto("item", ship[:4], "ticket", "BILL-1"))
            self.assertNotIn("Ship it", texts("--open"))
            self.assertEqual([i["ticket"] for i in self.json("items", "--status", "ticket")["items"]], ["BILL-1"])
            self.run_otto("item", ship, "open")
            self.assertIn("Ship it", texts("--open"))
            with self.assertRaises(SystemExit):
                self.run_otto("item", ship, "done", "BILL-1")
            with self.assertRaises(SystemExit):
                self.run_otto("item", ship[:3], "done")
            with self.assertRaises(SystemExit):
                self.run_otto("item", "ffffff", "done")
        self.assertFalse(any(f.name == "items.json" and f.parent != self.m.ROOT / ".otto"
                             for f in summary_only.iterdir()))

    def test_search(self):
        transcript = "".join(f"[10:00:{i:02d}] {'Dan' if i % 2 else 'Speaker 1'}: line {i}\n" for i in range(10))
        transcript += "[10:00:20] Speaker 1: the BACKFILL starts monday\n"
        kept = self.meeting(self.now - timedelta(hours=1), "kept", {
            "transcript.txt": transcript, "summary.md": SUMMARY, "speakers.json": {"speakers": {"Speaker 1": "Ted"}}})
        purged = self.meeting(self.now - timedelta(days=1), "purged", {"summary.md": SUMMARY})
        found = self.json("search", "backfill", "-C", "1")
        self.assertEqual(found["transcriptPurged"], [purged.name])
        hits = [(h["meeting"], h["source"], h["time"], h["section"]) for h in found["hits"]]
        self.assertIn((kept.name, "transcript", "10:00:20", None), hits)
        self.assertIn((purged.name, "summary", None, "Action items"), hits)
        transcript_hit = next(h for h in found["hits"] if h["source"] == "transcript")
        self.assertEqual([l["text"] for l in transcript_hit["lines"] if l["match"]],
                         ["[10:00:20] Ted (Speaker 1): the BACKFILL starts monday"])
        # Lines near each other come as one run.
        runs = self.json("search", "line [34]", "--regex", "--in", "transcript", "-C", "1")["hits"]
        self.assertEqual([[l["line"] for l in h["lines"]] for h in runs], [[3, 4, 5, 6]])
        text = self.run_otto("search", "backfill", "--since", "2d")
        self.assertIn(f"transcript purged, searched summary and notes only: {purged.name}", text)
        self.assertIn("> [10:00:20] Ted (Speaker 1): the BACKFILL starts monday", text)
        with self.assertRaises(SystemExit):
            self.run_otto("search", "x", "--in", "email")

    def test_last_is_the_newest_left_after_a_deletion(self):
        self.meeting(self.now - timedelta(days=2), "older")
        newest = self.meeting(self.now - timedelta(days=1), "newer")
        with unittest.mock.patch.dict(os.environ):
            for name in ("MEET_DIR", "OTTO_SESSION", "CLAUDE_CODE_SESSION_ID"):
                os.environ.pop(name, None)
            self.assertEqual(self.m.find_meeting("last", self.config), newest)
            with self.assertRaises(SystemExit):
                self.m.find_meeting("current", self.config)

    def test_show(self):
        transcript = "[19:33:00] Dan: before\n[19:34:10] Dan: during\n[19:40:59] Dan: end\n[19:41:00] Dan: after\n"
        folder = self.meeting(datetime(2026, 12, 15, 19, 30), "billing-sync", {"transcript.txt": transcript,
                                                                             "summary.md": SUMMARY})
        self.meeting(datetime(2026, 12, 15, 21, 0), "billing-retro", {"notes.md": "## Decisions\n- Retro\n"})
        out = self.run_otto("show", "sync", "--transcript", "--from", "19:34", "--to", "19:40")
        self.assertEqual(out.splitlines(), ["[19:34:10] Dan: during", "[19:40:59] Dan: end"])
        shown = self.run_otto("show", "backfill plan")  # by title
        self.assertIn("# Billing: backfill plan", shown)
        self.assertIn("Items:", shown)
        self.assertIn("no summary was written", self.run_otto("show", "retro"))
        self.assertEqual(self.json("show", folder.name)["items"][0]["text"], "Backfill from March.")
        with self.assertRaisesRegex(SystemExit, "matches 2 meetings"):
            self.run_otto("show", "billing")
        (folder / "transcript.txt").unlink()
        with self.assertRaisesRegex(SystemExit, "purged"):
            self.run_otto("show", folder.name, "--transcript")

    def test_recap(self):
        folder = self.meeting(self.now - timedelta(hours=1), "billing", {"summary.md": SUMMARY.replace(
            "Do we need a rollback?", "Do we need <script>alert(1)</script>?")})
        items = {i["text"][:12]: i["id"] for i in self.json("items")["items"]}
        plan = self.base / "recaps/plan.json"
        plan.parent.mkdir()
        plan.write_text(json.dumps({"title": "Since <yesterday>", "filters": {"since": "yesterday"}, "groups": [
            {"heading": "Backfill", "items": [{"ids": [items["Write the ba"], items["review the r"]], "note": "merge"},
                                              {"ids": ["nothere"]}]}]}))
        with contextlib.redirect_stderr(io.StringIO()) as err:
            out = self.run_otto("recap", str(plan), "--no-open")
        page = Path(out.strip()).read_text()
        self.assertEqual(Path(out.strip()), plan.with_suffix(".html"))
        self.assertIn("nothere", err.getvalue())
        self.assertIn("<h1>Since &lt;yesterday&gt;</h1>", page)
        self.assertIn("&lt;script&gt;", page)
        self.assertNotIn("<script>", page)
        self.assertIn(Path(folder / "summary.md").as_uri(), page)
        # The open items no group names are listed, and closed ones are not.
        self.assertIn("Not in a group above", page)
        self.assertIn("Book a room", page)
        self.assertIn("no owner", page)
        self.assertNotIn("Ask finance", page)
        self.assertIn("Do we need", page)

    def test_reindex(self):
        folder = self.meeting(datetime(2026, 12, 1, 9, 0), "old", {"summary.md": SUMMARY, "transcript.txt": "x\n"})
        self.meeting(datetime(2026, 12, 2, 9, 0), "nothing-said")
        out = self.run_otto("reindex")
        self.assertIn(f"{folder.name}: items.json (6 items), start, end and participants", out)
        saved = json.loads((folder / "items.json").read_text())
        self.assertEqual((saved["source"], len(saved["items"])), ("summary.md", 6))
        meeting = json.loads((folder / "meeting.json").read_text())
        self.assertTrue(meeting["started"].startswith("2026-12-01T09:00:00"))
        self.assertEqual(meeting["participants"], ["Dan"])
        self.assertIn("0 meetings updated", self.run_otto("reindex"))


if __name__ == "__main__":
    unittest.main()
