# Changelog

The project uses semantic versioning. Before 1.0.0, a minor version may change the command line interface, the config format or the status JSON format.

## Unreleased

- New builds fetch the update feed from the repository's new address under the `jnersn` account. Builds that already exist keep their old feed address.
- Debug builds of the app keep their own history, so running one no longer uses up the installed app's notifications or overwrites what it has seen.
- New logo colours: the app icon is a white mark on an apricot gradient in place of cream on navy, and the mark is larger and casts a small shadow.
- When the history cannot be saved, the panel's headline and VoiceOver say so instead of "Everything is fine", and the reason stays in view while a job is open. Long headlines wrap instead of being cut off.
- A run missed on a machine that may be offline is no longer hidden when the machine first comes back with its clock off or an answer Aikana does not understand.
- A run that a machine slept through is no longer called missed right after the wake when Aikana had looked in vain meanwhile. It gets its grace from the wake, as it does otherwise.
- When a file or a log line shows that a missed run did happen, the job's `command` checks are run at once. Before, the job could be reported as fine again and then as failed a minute later.
- A `command` check waits for a late run also when the run before it exited with an error. Before, it was run too early, and that result could be taken for the late run's for up to 15 minutes.
- A run that starts while Aikana is in the middle of a look, or that is made up for when the Mac slept in the middle of one, is no longer called missed later. A machine asked right before such a sleep is no longer reported to have its clock off.
- `generated_at` in `aikana status --json` is the time after the last job was looked at, not the time the look began, so no time in the document is later than it.
- Waking the Mac starts one look at every job, not two in a row.
- A job judged by its checks alone that has failed no longer shows as waiting again after every wake. It stays failed until its checks pass.

## v0.3.0

- `aikana status --json` prints the verdict on every job as one versioned JSON document for another program to show. It saves nothing, so asking does not overwrite the history the app keeps or use up notifications the app has yet to announce.
- The "Check for Updates Automatically" menu item now follows Sparkle's setting: when you answer Sparkle's first-run question, the toggle changes at once instead of at the next launch.

## v0.2.0

- Automatic updates with Sparkle: the menu has "Check for Updates…" and "Check for Updates Automatically", and an update found in the background shows as a line in the panel.
- The `aikana` command line tool ships inside the app.
- Releases are a signed, notarized disk image.
- The menu bar shows Aikana's own mark in place of the clock symbols, with a badge on it for attention and failure.
- The app has an icon, so notification banners show it. Debug builds use their own bundle ID and the name "Aikana Dev", so they no longer share the installed app's settings, notification permission and login item.
- The job detail is redesigned: a headline and explanation, a strip of the recent runs, the scheduler's state, checks that fold into one line when all pass, and the end of each log with Reveal and Open Log. The history keeps the last 30 runs of each job.
- The panel groups jobs under "Needs attention", "Fine" and "Unknown", shows a status badge in the header and says in the footer whether notifications reach you.
- The app and the command line tool were renamed from Ajoissa to Aikana. The command is `aikana` and the config is `~/.config/aikana/config.json5`.
- Released under the MIT license.
