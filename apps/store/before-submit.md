# Before every App Store submit

The tap test runs on every TestFlight build and blocks the upload if tapping emails fails. These are the
things to try by hand on the TestFlight build, on an iPhone, before we submit. About two minutes.

1. Open the app and tap an email in the inbox. It opens.
2. Go back and tap a different email. It opens.
3. Reply to an email and send it (to yourself).
4. Swipe an email to archive it, then Undo.
5. Tap Select, tick two emails, tap Done. Then tap an email and it opens.
6. Pull down to refresh the inbox.
7. Open a different folder from the sidebar and tap an email there.
8. Try the same first two steps on the Mac with a click.

If any step fails, we don't submit.
