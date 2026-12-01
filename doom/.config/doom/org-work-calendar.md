# Work tasks in Calendar

Work TODOs sync with the dedicated **Org Tasks** calendar through macOS Calendar.
Your main Wise calendar is imported read-only and is never modified. Personal
sync has separate controls. Google Tasks and
Apple Reminders are separate services and are not connected by this bridge.

## Daily use

Open **Work sync** with `SPC n i`, or click the Work/Wise badge in an agenda or
the graphical week. `SPC n I` opens the separate personal integration.
The work panel contains status, last-attempt/success times, pause/resume, sync,
permission, preview and recovery actions. Opening it never starts a sync.

- Create and edit tasks in `work.org`. Only scheduled, unfinished TODOs become events.
- Timed tasks without an end time get one hour. Explicit time ranges keep their duration.
- Date-only tasks become all-day **free** events; timed tasks initially block busy time.
- Move or rename an event in Org Tasks to change the TODO's schedule or title.
- New, nonrecurring events in Org Tasks become TODOs under the work Inbox.
- Mark a linked TODO done, or remove its schedule, to remove its unchanged event.
- Task bodies, tags, attachments, priorities and TODO state are not sent to Calendar.
  Event descriptions are not imported. Calendar has no equivalent of a TODO state.
- Org repeaters publish only their current scheduled occurrence as a nonrecurring
  event. Marking one done in Org advances that same event to the next scheduled
  date. Calendar moves preserve the Org repeater; edit repeat rules in Org.

`M-x my/org-work-calendar-sync` syncs now. With `C-u`, it previews without changes.
`M-x my/org-work-calendar-status` shows the last run. The optional timer runs every
two minutes while Emacs is open; macOS Calendar's Google refresh adds its own delay.

New calendar imports cover the past 30 days and next 180 days. Linked events are
also fetched by identity outside that window. New scheduled Org TODOs are exported
regardless of date. Deadlines and unscheduled TODOs are not exported.

## Conflicts and recovery

If both sides changed differently, neither side wins automatically. `SPC n i`
shows Org, Calendar and last-agreed values with buttons for each review item.
You can also visit the linked heading and run `my/org-work-calendar-resolve`:

- **Keep Org** prepares the Org version for the next sync.
- **Keep Calendar** updates the title and schedule, retaining the body and TODO state.
- **Unlink and unschedule** removes scheduling and the link, not the task or event.
  An event left in Org Tasks may be imported again on the next sync.
- **Recreate missing event** preserves the scheduled task and clears its old link,
  so the next sync creates a replacement. Confirm in Google that it really is gone
  before choosing this, not just temporarily missing from Calendar's local cache.

A missing remote event never silently removes a task's schedule. Resolve it by
unlinking and unscheduling, then reschedule if you want to create a replacement.
Google recurring series and events with attendees need review and are not synced
as tasks. Org TODO repeaters are supported as described above.
Deleting or archiving an entire heading is not a supported way to remove its event:
complete or unschedule it before removing the heading.

Unsaved or externally changed Org buffers are skipped. If Org changes while a
calendar write is running, the result is not written over your edits. An interrupted
write leaves a private journal in `~/.local/state/org-work-calendar/pending.json`
and blocks further writes. Preview and review both sides, then run
`my/org-work-calendar-retry` to archive the journal and retry explicitly.

Sync also stops if a link drawer is no longer readable by Org. Keep the
`:PROPERTIES:` drawer directly after the heading's planning line, before body
text. When editing files outside Org commands, keep `CLOSED`, `SCHEDULED` and
`DEADLINE` on that planning line and do not insert paragraphs above the drawer.

## Setup and privacy

1. Create Org Tasks in the intended Google account and verify its sharing settings.
   The helper does not enforce event privacy. Titles are sent to that calendar.
2. Run `org-calendar-bridge-install`. It needs the macOS Swift compiler.
3. Launch the installed app to request permission:

   ```sh
   open "$HOME/.local/share/org-calendar-bridge/Org Calendar Bridge.app" --args authorize
   ```

4. Allow full calendar access in the macOS prompt. Background sync never requests
   permission. Rebuilding the ad-hoc signed helper can require granting access again.
5. Set `my/org-work-calendar-id` and `my/org-work-calendar-source` to the exact IDs
   discovered by the helper, in `~/.config/doom-private/org-work-calendar.el`.
   Calendar names alone are not used to select a destination. The helper also
   requires the selected calendar to remain writable and named Org Tasks.
6. Preview, run one manual sync, and check the results before enabling
   `my/org-work-calendar-mode`. Set `my/org-work-calendar-startup` to `t` in the
   private settings to enable the timer on future starts.

Use `M-x my/org-work-calendar-mode` to stop the timer. This leaves existing tasks
and events in place. The app needs broad EventKit permission, but writes are pinned
to the selected calendar and source IDs. No separate Google credentials are stored.

## Main Wise calendar and week colors

The Wise meetings section in `SPC n i` provides **Connect Wise read-only**, refresh,
pause/resume and a link to the generated cache. Source selection is pinned by ID
in private settings. The cache includes the past 30 and next 180 days, expands
recurring meetings into occurrences, and refreshes every five minutes while Emacs
is running. Calendar.app's own refresh schedule also affects freshness.

`calendar-wise.org` joins the work agenda and graphical week, with `[Wise]` titles.
It contains no meeting descriptions or attendee details. It is read-only in Org
and excluded from Syncthing; edits must happen in Google or Apple Calendar.
Unsaved cache edits or a non-generated file at that path stop the import rather
than being overwritten. Work and Wise pause/resume controls affect the current
session; private startup settings govern future Emacs starts.

`SPC n v` uses source colors for block accents and tinted fills:

| Source | Color | Face to customize |
| --- | --- | --- |
| Work TODOs | Teal | `my/org-week-work-task` |
| Personal TODOs | Orange | `my/org-week-personal-task` |
| Local work events | Gold | `my/org-week-work-event` |
| Personal calendar events | Pink | `my/org-week-personal-event` |
| Read-only Wise meetings | Green | `my/org-week-wise` |

These colors do not mirror Google's palette. TODO labels remain in task titles;
deadlines keep their warning color. Wise meetings cannot be dragged, renamed or
deleted in the week view. Org repeaters' rules remain editable only in Org.

The palette is not restricted: the grid accepts RGB hex colors and Emacs color
names. Its built-in names are blue, cyan, teal, indigo, purple, pink, red, orange,
yellow, lime, green, brown and graphite. The faces above
provide separate dark/light shades; their defaults live in
[the week configuration](lisp/org-calendar-view.el).

## Preview Wise availability protection

In `SPC n i`, press **b** or select **Preview Wise availability**. This opens a
separate graphical week named **Wise Availability Preview**. It reads local
sources only; it does not contact Google or EventKit, request permission, create
calendar events, save source files or enable a new sync timer.

The preview shows existing `[Wise]` entries for context, plus proposed Busy blocks:

| Source | Proposed title on Wise |
| --- | --- |
| Timed work TODO or local work focus event | Focus |
| Timed personal event not marked Free | Unavailable |

If existing Wise entries recorded as Busy or Unavailable already cover the full
source time, the preview lists it as **already covered** and proposes no duplicate.
Adjacent Busy entries can provide coverage together; a gap or partial overlap
does not count as full coverage. Free, tentative and unknown availability are not
assumed to protect the time. Event titles alone never prove coverage.

Proposed blocks retain the source time range but not its title, tags, state or
notes. They use the Wise color. All-day events, date-only tasks, deadlines and
personal TODOs do not produce blocks. Cancelled/declined recurring occurrences
and personal events with a recorded sync conflict are also excluded. Unsaved or
externally changed source buffers are skipped with a warning instead of saved.

Use **H/L** for previous/next week, **r** to reread local data, **?** for counts,
skipped items and limitations, **RET** to visit a source, and **q** to close.
Editing, dragging and creating in the preview are blocked. Existing source-sync
timers keep running independently; the preview never starts one.

**Availability protection is not enabled.** The preview represents the proposed
primary Wise view, not a coworker's live free/busy view. If source and target
calendars are both displayed in Google, actual mirroring could show duplicate
blocks there. Before implementing writes, verify the actual work primary calendar
and its effect on a coworker's Find a time view. Personal single-event RSVP data
is not recorded in the local Org cache, so review those proposals before enabling
any mirroring. This is ordinary Busy time, not Google's special Focus/Out of office
types: it would not provide automatic declines or Chat DND.

## Remaining work-event capture gap

The `e` work-event capture still targets `calendar-work.org`, which is local-only.
The EventKit task bridge reads scheduled TODOs from `work.org`, not that event
file. Do not use this legacy capture path for an event you expect in Google.
Choosing whether replacement event capture targets Org Tasks (private blocks) or
Wise (actual work appointments) is separate from the existing task integration.
Main Wise writes remain disabled until an explicit event-editing path is built.

## Verification

Run `tests/org-work-calendar-test.el` using the runner described in
[the test guide](tests/README.md). The tests use fake records and disposable Org
buffers; they do not access Calendar or Google. Swift compilation checks the bridge.
Live checks must separately verify create, move/rename, completion, stale-write
refusal and the Google web round trip. Do not run live tests against other calendars.

The native bridge also has a setter regression test that needs no permission and
makes no calendar writes:

```sh
"$HOME/.local/share/org-calendar-bridge/Org Calendar Bridge.app/Contents/MacOS/org-calendar-bridge" self-test
```

It checks all-day date boundaries, nil timezone, repeated updates, and conversion
between timed and all-day events. Live all-day checks must also confirm that the
event remains in Google's all-day strip after Calendar has refreshed from Google.
The old bridge assigned a timezone after setting all-day, which EventKit silently
converts into a midnight-to-23:59:59 timed event. The repair recognizes only our
own URL-marked events with an unchanged date-only Org baseline and that exact
one-second boundary error. Other remote time edits still follow normal two-way sync.
