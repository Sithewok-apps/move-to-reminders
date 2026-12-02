# Move to Reminders

An iOS app that copies Microsoft To Do lists into Apple Reminders. It brings over titles, notes, due dates, reminder times, repeats, priority, steps and, optionally, completed tasks.
- Read-only access to Microsoft (Tasks.Read). Everything runs on the device, and nothing is sent to us.
- A Today tab shows reminders that are due.
- Free: one list, up to 50 tasks. Pro ($4.99, one-time purchase): every list.

Build: XcodeGen (`project.yml`) → TestFlight via the shared ios-pipeline workflow (`.github/workflows/testflight.yml`).
Microsoft client ID: `MSClientID` in `project.yml` (a public value, not a secret).

[Privacy policy](PRIVACY.md) · [Store listing](APP_STORE.md)
