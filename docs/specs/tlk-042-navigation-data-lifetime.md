# TLK-042 — Navigation and data lifetime

**Status**: Implemented and validated in the dev app; remaining budgets below
**Owner**: Talkie macOS
**Date**: 2026-09-05
**Studio**: /eng/tlk-042

## Outcome

Returning Home must reveal the existing page, including its scroll position and
meeting selection. Navigation must not reload history, scan capture files, or
replace an unchanged database subscription. Opening a recent item must preserve
that item's identity through to its detail view.

This is a code-first performance change. The Studio follow-up is to expose this
document at `/eng/tlk-042` for architecture review. It does not introduce a new
visual surface.

## Evidence that drove the change

On the dev build before this change, three measured Home returns reported data
readiness at 2,787–3,205 ms. Shell readiness was 1,484–1,893 ms. Two profiled
returns each contained about 2.3 seconds of main-thread timer samples in SwiftUI
layout sizing stacks. These are inclusive samples, not isolated timings for a
specific Home component.

The source exposed overlapping causes:

- `AppNavigation` destroyed Home when its selected section changed.
- Both `HomeScreen` and `ScopeHomeView` loaded data on appearance.
- Home derived recent categories from the Library's mutable, filtered first page.
- Capture projection explicitly rescanned the screenshot directory on mount.
- Library appearance cancelled and recreated an identical GRDB subscription.
- Capture clicks discarded their URL and navigated through the retired gallery
  route to the unselected Library.

The profiler also showed WebKit creation during capture opening. The new host
retains one empty web view between sessions and prepares it after Home's initial
load. Session callbacks, document state, and temporary files are still released.

## Ownership model

| Owner | Lifetime | Data | Refresh trigger |
| --- | --- | --- | --- |
| Home view | Window | Scroll, meeting selection, active capture | User interaction |
| `HomeDataStore` | App | Home snapshot, capture media, directory snapshot | Database change or explicit reconciliation |
| `RecordingsViewModel` | App | Current Library query and page | Query change or database change |
| `RecordingDetailStore` | Mounted detail | One object by ID | Selection change or database change |
| `TalkieMediaIndex` | App | Decoded asset metadata and file resolution | Changed asset signature or explicit file reconciliation |
| Capture WebKit spare | App, one view | Empty rendering host | Reused on open; returned empty on close |

Home's normal data path is now:

1. Start one GRDB observation.
2. Read at most three memos, three dictations, three notes, twelve capture
   records, and twelve meeting records. Read today's counts independently of
   these windows. Read distinct dictation days for the streak.
3. Compare the complete result, including content, with the prior result.
4. If the result changed, update the affected snapshot. Rebuild capture
   presentation only when capture records or file entries changed.
5. On navigation back, reveal the retained Home view. Perform no data read.

The small overfetch for meetings allows existing digest eligibility filtering.
The capture directory remains a compatibility source for standalone screenshots
that have no database row. It is cached across navigation. Initial load, changed
capture records, sync, external writer notifications, and app activation can
reconcile it. Tray changes rebuild the in-memory merge without scanning files.

Local writes are observed by GRDB. External writer, sync, activation, and day
change notifications are coalesced before reconciliation. Reconciliation keeps
the last good data visible and discards superseded asynchronous results.
An unchanged reconciliation must not publish a new Home snapshot.

Home's per-category counts query the whole category, rather than counting the
three displayed rows. Same-count edits and deletions participate in equality.
A day change updates today counts and streak even without a database write.

Library observation identity includes its filter SQL, ordering, and page limit.
Reopening the same query retains its subscription and loaded page. Explicit
external refresh remains a separate operation. Late callbacks from a superseded
query cannot overwrite the current query.

Detail loading is separate from list loading. Home passes the known record as
an immediate seed for the first inspector layout. The detail observes that ID
directly, even if the current Library page does not contain it. List refreshes must not silently select a
different object. Explicit filter/search changes clear the selection.

Workflow history on Home now fetches three completed runs and today's count,
rather than loading and filtering every workflow run. The existing executor
continues to apply newly completed runs to its cached Home state. Explicit
reconciliation also updates workflow history, and a failed read preserves the
last successful result.

Navigation and editor presentation bindings are read in small subtrees. The
Home content does not subscribe to those values just to enable shortcuts.
A fixed viewport bounds page layout. An AppKit container owns the Home host
and the visited main-sidebar page hosts; its active host receives the viewport
directly, without negotiating the whole page's intrinsic size with the sidebar.
Home stays mounted and hidden while inactive. Other pages detach on departure
so SwiftUI appearance, keyboard-monitor teardown, and task cancellation still
run. The finite sidebar cache retains their view state for the next visit.
Parameterized routes retain only the currently displayed host.

## Limits and next architectural steps

This change establishes a retained, bounded read model. It does not introduce a
server-style change cursor or a new database schema. GRDB still reruns bounded
queries when an observed table changes; equality suppresses unchanged UI work.

The next step for the file-backed capture model is a durable capture manifest
with insert, update, and deletion events. That would remove directory enumeration
from reconciliation as well as navigation. A timestamp-only cursor is insufficient:
it can miss deletions, same-count edits, and files materialized after their row.

Use a monotonically increasing committed revision and retain deletion events.
Capture, import, sync, and file-materialization producers must all participate.
Consumers apply revisions to their own projections and perform a complete
reconciliation only when their cursor is missing or too old. Treat this as a
storage contract, rather than adding a different polling loop to every view.

The other useful storage boundary is a dedicated `HomeRecordSummary` type.
The present snapshot bounds the number of full records to 33. Summary rows
would also bound text and attachment payloads, while detail loaders remain
responsible for complete records. Do not represent a partial summary as a
complete `TalkieObject`.

On the current 957-record dev library, read-only SQLite probes showed recent
captures and memos using `idx_recordings_type_created`. Median query times
over 20 reads were 0.122 ms and 0.053 ms respectively. Today's grouped count
took 0.532 ms and used `idx_recordings_deletedAt`, so it still examines live
history. These are SQL probes, not full Swift/GRDB or UI timings. For larger
libraries, measure that aggregate before adding a date-range index or a
maintained daily summary. Bounded output does not imply bounded aggregate work.

The word total still uses the existing `DictationStore` aggregate cache. Other
screens still use legacy loaders. Migrate them to explicit query owners as they
are reviewed, rather than creating an unbounded global collection or retaining
every screen. Store lifetime and view lifetime are separate decisions.

## Validation

- Bounded snapshot tests cover category overflow, accurate today counts beyond
  the visible window, unchanged result equality, same-count edits, deletion,
  and day rollover.
- Media index tests cover signature reuse and explicit directory invalidation.
- Ten focused tests passed: three Home snapshot tests, three object reader
  tests, and four media index tests. The macOS dev build passed.
- Runtime checks verified direct capture identity, editor Back, Library to
  Home, retained nonzero scroll position and meeting selection, and a memo
  detail whose ID was absent from the loaded 100-item Library page.
- Navigation has no Home subscription or directory refresh call. Repeated Back
  checks produced no subscription or snapshot events before Home shell readiness.
  Unchanged reconciliations also occurred during this UI session, including
  shortly after one return. Activation, sync, and external notifications remain
  explicit freshness triggers; the present log does not distinguish their reasons.
- The initial target for an unchanged Home return is under 100 ms. Report shell
  readiness separately from cached data readiness and capture canvas readiness.
  These application markers do not prove the compositor's final presented frame.

### Measured result

The final dev executable was verified under `~/Applications/dev/Talkie/`, built
at 2026-09-05 16:34 UTC. Checks on that build and the preceding builds of the
same Home retention code produced these ranges:

| Interaction milestone | Before | After |
| --- | --- | --- |
| Library to Home: data available | 2,787–3,205 ms | 87–117 ms, cached |
| Library to Home: shell ready | 1,484–1,893 ms | 198–262 ms |
| Capture to Home: shell ready | No direct Home editor route | 78–116 ms |
| Home capture click: editor shell ready | Opened unselected Library | 41–170 ms |
| Home capture click: canvas ready | Required an additional manual open | 326–827 ms |

These are individual debug-build observations, not percentiles or a controlled
benchmark. The final-build round trip measured 241 ms for Library to Home and
78 ms for capture to Home. Capture shell/canvas readiness measured 170/827 ms.
The separate markers prevent an early shell from being reported as a finished
canvas. Content-free evidence is retained beside this task's performance report.

The under-100-ms target is not consistently met. Library opening remains the
largest navigation cost: memo opening measured 839–1,361 ms for shell readiness,
despite already having its data and seeding the selected record. The earlier
profile found substantial SwiftUI layout sizing work in Library entry. Profile
the Library's initial list and inspector layout next; another data cache alone
will not resolve that cost. Capture document loading also remains variable even
with a reusable WebKit host. The exact-ID seed fixes selection and avoids an
intentional empty first selection; these measurements do not establish a speed
gain from that final adjustment alone.

### September 7: native page hosting

The next profile confirmed that main-thread SwiftUI layout negotiation dominated
page changes. The initial 45-second trace contained 8,536 main-thread samples;
over 5,400 included `sizeThatFits` and 4,238 included HStack explicit alignment.
These inclusive counts overlap. They identify a layout boundary problem rather
than another missing database cache.

The implementation now:

- Bounds the routed page independently of the sidebar and terminal footer.
- Uses an AppKit container with `NSHostingView.sizingOptions = []` and explicit
  frames. Page contents remain SwiftUI; there is no wholesale screen rewrite.
- Retains the finite set of main-sidebar page hosts per window. Home has a
  stable input wrapper, avoiding reconstruction of its stored service objects
  merely because the parent route changed. Child data and environment
  observations remain live.
- Publishes sidebar route state and navigation parameters in one event.
- Uses cached date-format styles instead of constructing a formatter per
  Library row.
- Attributes Library data readiness to the active presentation. The shared
  view model no longer labels unrelated pages ready when its query completes.
- Records `nav_page_layout` after native host layout. The existing
  `nav_shell_visible` task marker remains separately reported.

The measured executable was verified at
`~/Applications/dev/Talkie/Talkie.app`, PID 37116, version 2.5.44, built at
2026-09-07 14:41:37 UTC from the dirty checkout based on `777eb1f9ecc6`.
One first-visit sweep and two warm sweeps ran without Instruments attached,
from 14:41 through 14:42 UTC. Library contained 1,021 records with 50 loaded.

| Main page | First native layout | Warm native layout, two visits | Warm shell marker, two visits |
| --- | ---: | ---: | ---: |
| Library | 722 ms | 238–289 ms | 256–402 ms |
| Compose | 381 ms | 107–189 ms | 117–397 ms |
| Editor | 256 ms | 143–210 ms | 147–223 ms |
| Context | 172 ms | 82–96 ms | 110–180 ms |
| Logs | 159 ms | 85 ms | 100–128 ms |
| Learn | 243 ms | 105–191 ms | 231–275 ms |
| Models | 347 ms | 105–127 ms | 114–138 ms |
| Actions | 81 ms | 65–68 ms | 72–74 ms |
| Workflows | 129 ms | 99–105 ms | 105–110 ms |
| Terminals | 198 ms | 121–132 ms | 134–143 ms |
| Home | 90 ms | 117–128 ms | 121–131 ms |

For context, September 6 shell-marker medians were Library 903 ms (19 visits),
Compose 931 ms (20), Editor 887 ms (5), Context 557 ms (6), Workflows 612 ms
(46), and Home 496 ms (15). The new warm measurements improve substantially
on that history, but this is not a controlled percentage-speedup experiment:
builds, warm state, and other dirty-checkout changes differ.

The final 20-second Library/Actions profile had 2,771 main-thread samples,
160 including `LayoutEngineBox.sizeThatFits` and 120 including HStack explicit
alignment. Most remaining sampled work was still SwiftUI graph/layout work;
1,541 samples included `NSHostingView.layout`. Trace duration and interactions
differ from the initial trace, so these totals are diagnostic evidence, not
direct wall-clock savings. Hidden Home body work was reduced but not eliminated.

Native checks on this build verified all eleven main routes, retained nonzero
Home scroll and meeting selection, absence of hidden Home content from the
accessibility tree, retained Library search, the uncached All Memos route and
Back, exact capture identity and editor Back, existing terminal sessions,
Settings About/Storage/Appearance, and settings-column resize and restoration.
The legacy Library's load hook was also changed to an appearance task so its
query and keyboard activation pair with departure cleanup under retained hosting.
The final lifecycle-adjustment build passed and was relaunched from the verified
dev executable (14:48:57 UTC, PID 41338); a Library/Home smoke check passed.
The timing sweep above predates only that legacy-Library lifecycle adjustment.
The non-Scope Library was source-reviewed and built, but not separately exercised
in this native UI session. No new automated UI suite was run.

The under-100-ms target remains unmet across all pages, especially first visits,
Library, and Editor. Native layout is not a compositor-presented frame or a
WebKit document-ready milestone. Settings subsections were functionally checked
but do not yet have individual navigation measurements. Next measurement work
should separate Library list layout from its empty inspector, and attribute the
remaining root-window graph updates before choosing another AppKit boundary.
Do not add speculative preloading or report cached data as a finished page.
