# Work Reminders — Shared Data Format Specification (v2)

This document specifies the on-disk file formats, data codecs, repeat math, completion/merge semantics, and markdown block grammar used by Work Reminders. It is the language-neutral contract shared by all implementations (Swift on macOS/iOS, Kotlin on Android, Blood on Windows). All implementations **must** read and write byte-identical files and pass the golden fixtures in [`spec/fixtures/`](../spec/fixtures/README.md).

This spec describes **current Swift behaviour** as of format v2. Ambiguities or quirks found in the current Swift code are explicitly recorded in [§13 Open questions](#13-open-questions) rather than silently changed.

---

## 1. Files & Container Rules

*Swift references:* `ReminderFileStore` (`ios/WorkReminders/ReminderFileStore.swift`), `ReminderParser.splitLines` (`ios/WorkReminders/ReminderCore.swift`), `CompletedLog.splitLines` (`ios/WorkReminders/Shared/CompletedLog.swift`), `ReminderStore` (`WorkReminders.swift`).

### 1.1 Filenames
All files live directly inside the user's configured sync/data folder:

| File | Purpose | Used by |
|---|---|---|
| `reminders.tsv` | Active reminders (TSV v2) | Mac, iOS, Android, Windows |
| `completed.tsv` | Append-only log of completed reminders (TSV v2 with `completedAt`) | Mac, iOS, Android, Windows |
| `notified` | Deduplication ledger of reminders that already fired a local alert | Mac (desktop; iOS schedules OS notifications/alarms directly) |

### 1.2 Encoding & BOM
- **Written:** UTF-8, **no BOM** (`Data(text.utf8)`).
- **Read:** UTF-8 (`String(contentsOf:encoding:.utf8)`). Current Swift code does **not** strip a leading UTF-8 BOM (`U+FEFF`); see [§13.1](#13-open-questions). If a file contains invalid UTF-8 bytes, reads fail and writes are aborted so the original bytes are never overwritten.

### 1.3 Line Endings & Trailing Newline
- **Written:** Always Unix LF (`\n`, `0x0A`).
  - When a file contains one or more lines: `lines.joined(separator: "\n") + "\n"` (single trailing LF).
  - When a file contains zero lines (e.g. after removing the last reminder or clearing completed): empty string `""` (0 bytes, no trailing newline).
- **Read (`ReminderParser.splitLines`, `CompletedLog.splitLines`):**
  1. Split on LF (`\n`) and CRLF (`\r\n`), keeping empty subsequences.
  2. If any resulting segment ends with a trailing CR (`\r`), strip that single trailing `\r`.
  3. If the final element is `""` (produced by a trailing newline), drop that single final `""`.
  - Empty input `""` yields `[]`.
  - Input `"\n"` yields `[""]` (one blank line).
  - Input without a trailing newline (`"a\nb"`) yields `["a", "b"]`.
  - Standalone CR (`\r` not followed by `\n`) is **not** a line separator in `splitLines` (only a trailing `\r` at the end of a segment is stripped).
  - *Note:* `WorkReminders.swift` (`ReminderStore.splitLines`) has a CRLF discrepancy; see [§13.2](#13-open-questions).

### 1.4 Blank Lines, Comments & Unknown/Garbage Lines
- **Comments:** There is **no** comment syntax. Lines beginning with `#` are parsed like any other line (if they contain 3+ tab-separated fields with non-empty field 0 and field 2, they parse as a reminder; otherwise they fail parsing and are ignored on read).
- **On parse (`ReminderParser.parseReminders`, `CompletedLog.entries`):** Blank lines and malformed lines (fewer than 3 tab-separated fields, empty `id`, or empty `title`) are silently skipped.
- **On targeted edits (`removeReminder`, `reinsert`, `appendReminder`, `replaceReminder`, `mutateReminderLine`, `CompletedLog.appending`, `CompletedLog.removing`):** Untouched lines — including blank lines, malformed lines, or lines with extra columns — are preserved **verbatim** in their original line order (with line endings normalized to LF).
- **On merge:**
  - `mergeReminderTexts(folder:device:)` preserves all lines from `folder` verbatim (including blank/malformed lines) and skips invalid lines from `device`.
  - `CompletedLog.merging(folder:device:)` drops empty lines (`line.isEmpty`) from both sides, while keeping non-empty lines deduplicated by exact line equality.

### 1.5 Ordering on Write vs Display
- **`reminders.tsv` on write:** File order is preserved on edits; new reminders are appended to the end; undo reinserts at the previous line index (clamped to `0...lines.count`). The file is **not** sorted on disk.
- **`reminders.tsv` on display (`ReminderParser.parseReminders`):** Sorted by due date ascending:
  - If both reminders have a parseable `dueDate`, compare `lhs.dueDate < rhs.dueDate`.
  - Otherwise (at least one has `dueDate == nil`), compare `lhs.dueRaw < rhs.dueRaw` lexicographically (Unicode scalar / UTF-8 code-unit order). Because `'0'..'9' < 's'`, dated reminders sort before `"someday"`, while unparseable strings starting with `'0'` (e.g. `"0000-bad"`) sort before `"2026-..."`.
- **`completed.tsv` on write:** Append-only (newest appended at the end of the file).
- **`completed.tsv` on display (`CompletedLog.entries`):** Sorted by `completedAt` descending; see [§8.4](#84-listing--ordering-completedlogentriesin).

---

## 2. Line Format v2

*Swift references:* `ReminderTSVLine` (`ios/WorkReminders/Shared/ReminderTSV.swift`), `ReminderLine` & `ReminderParser` (`ios/WorkReminders/ReminderCore.swift`).

### 2.1 Column Layout
Fields are separated by a single ASCII horizontal tab (`\t`, `0x09`):

```
id \t due \t title [\t notes [\t meta]]
```

| Index | Name | Required on parse | Description |
|---|---|---|---|
| 0 | `id` | Yes (non-empty) | Stable reminder identifier |
| 1 | `due` | Yes (may be empty on parse; see §13.4) | `"yyyy-MM-dd HH:mm"`, `"someday"`, or free text |
| 2 | `title` | Yes (non-empty) | Single-line reminder title |
| 3 | `notesField` | Optional (default `""`) | Single-line encoded markdown notes (`NotesCodec`) |
| 4 | `meta` | Optional (default empty) | Compact JSON metadata (`ReminderMeta`) |
| 5+ | *(extra)* | Ignored on parse | Ignored by `ReminderTSVLine(line:)`, omitted if line is re-encoded |

### 2.2 Parsing (`ReminderTSVLine.init?(line:)`)
1. Split `line` by `"\t"` keeping empty subsequences.
2. Reject (return `nil`) unless `fields.count >= 3 && !fields[0].isEmpty && !fields[2].isEmpty`.
3. `id = fields[0]`, `due = fields[1]`, `title = fields[2]`.
4. `notesField = fields.count >= 4 ? fields[3] : ""`.
5. `meta = fields.count >= 5 ? ReminderMeta.decode(fields[4]) : .empty`.
6. Decoded `notes` is `NotesCodec.notes(fromField: notesField)`.

### 2.3 Encoding (`ReminderTSVLine.text`)
Let `metaField = meta.encodedField`:
- If `metaField` is empty and `notesField` is empty → `id\tdue\ttitle` (**3 fields**, no trailing tabs).
- If `metaField` is empty and `notesField` is non-empty → `id\tdue\ttitle\tnotesField` (**4 fields**).
- If `metaField` is non-empty → `id\tdue\ttitle\tnotesField\tmetaField` (**5 fields**; when `notesField` is empty this produces two adjacent tabs `\t\t` between `title` and `metaField`).

### 2.4 Field Sanitization & Construction (`ReminderLine.make`, `ReminderLine.sanitizeField`)
`ReminderLine.sanitizeField(_ s: String)`:
- Splits `s` on Unicode whitespace and newline characters (`CharacterSet.whitespacesAndNewlines`), drops empty components, and joins the remaining pieces with a single ASCII space (`" "`).
- This removes leading/trailing whitespace and collapses internal tabs, newlines (`\n`, `\r\n`, `\r`), and repeated spaces into single spaces, guaranteeing that `id`, `due`, and `title` never contain raw tabs or newlines.

`ReminderLine.make(id:dueRaw:title:notes:meta:)`:
1. `cleanID = sanitizeField(id)`
2. `cleanDue = sanitizeField(dueRaw)`; if empty, replaced with `"someday"` (`ReminderLine.undatedDue`).
3. `cleanTitle = sanitizeField(title)`
4. `detailsStr = NotesCodec.field(fromNotes: notes)`
5. Strips `completedAt` (`activeMeta.completedAt = nil`) so `completedAt` never leaks into active `reminders.tsv` lines (see [§13.9](#13-open-questions) regarding Mac `WorkReminders.swift`).
6. Encodes via `ReminderTSVLine(id: cleanID, due: dueStr, title: cleanTitle, notesField: detailsStr, meta: activeMeta).text`.

### 2.5 ID Rules & Generation (`ReminderLine.makeID`)
Given `title`, `existingIDs`, and a `randomSuffix` generator (default: 6 characters uniformly chosen from lowercase ASCII alphanumeric `a-z0-9`):
1. Lowercase `title`.
2. Build `slug` by scanning each character:
   - If ASCII `a`–`z` (`0x61`–`0x7A`) or `0`–`9` (`0x30`–`0x39`), append it and set `lastWasHyphen = false`.
   - Otherwise (spaces, punctuation, emoji, non-ASCII letters such as Persian or accented Latin), if `!lastWasHyphen`, append `"-"` and set `lastWasHyphen = true`.
3. Strip all leading `"-"` and all trailing `"-"`.
4. If `slug.count > 32`, take the first 32 characters and strip any trailing `"-"`.
5. If `slug` is empty, set `slug = "reminder"`.
6. Repeatedly generate `candidate = "\(slug)-\(randomSuffix())"` until `candidate` is not in `existingIDs`.

### 2.6 `due` Syntax & Time Zone Semantics
- **Dated form:** `yyyy-MM-dd HH:mm` (24-hour clock, zero-padded on write, Gregorian calendar, `en_US_POSIX` locale).
  - Interpreted as **local wall-clock time** in the device's current time zone (`TimeZone.autoupdatingCurrent`), with seconds implicitly `:00`.
  - No time zone offset or `Z` suffix is stored: a reminder set for `09:00` fires at `09:00` local time wherever the device is.
  - Due check (`Reminder.isDue(at:nowRaw:)`): if `dueDate != nil`, `dueDate <= now`; otherwise lexicographical `dueRaw <= nowRaw` (where `nowRaw` is `now` formatted as `yyyy-MM-dd HH:mm`).
- **Undated form:** Exact literal `"someday"`. `dueDate` is `nil`; since `"someday" > "2026-..."`, `isDue` is `false`.
- **Free-text form:** Any other non-empty string (e.g. `"next quarter"`) is preserved on read/write with `dueDate = nil`.
- *Note:* Foundation `DateFormatter` leniency on invalid calendar dates/unpadded digits is noted in [§13.3](#13-open-questions).

### 2.7 Legacy v1 Lines
Format v1 lines had 3 or 4 columns (`id\tdue\ttitle[\tdetails]`) with no 5th metadata column, where `details` stored text paragraphs and backtick-wrapped shell commands (`` `cmd` ``) joined by `" ;; "`.

Mapping to v2:
- Every v1 line is already a valid v2 line with `meta = .empty`.
- `NotesCodec.notes(fromField: notesField)` turns `"Intro ;; `open ~/report` ;; More"` into `"Intro\n`open ~/report`\nMore"`.
- `MDParser.parse(notes)` recognizes each standalone `` `...` `` line as a `.command` block (see [§11.2.7](#1127-legacy-command-line)), and `MDParser.codeCommands` extracts it identically to v1.
- For legacy UI/inspection compatibility, `ReminderParser.parseDetails(_ raw:)` splits `notesField` by `" ;; "`, drops empty chunks, and maps chunks with `count >= 2 && hasPrefix("`") && hasSuffix("`")` to `.code(inner)` and all others to `.text(chunk)` (see [§13.10](#13-open-questions) for minor differences vs `MDParser`).

---

## 3. Notes Codec (`NotesCodec`)

*Swift references:* `NotesCodec` (`ios/WorkReminders/Shared/NotesCodec.swift`).

Separator constant: `" ;; "` (ASCII space, semicolon, semicolon, space).

### 3.1 Encoding (`NotesCodec.field(fromNotes notes: String) -> String`)
1. If `notes` is empty, return `""`.
2. Normalize line endings: replace `"\r\n"` with `"\n"`, then replace `"\r"` with `"\n"`.
3. Split on `"\n"` keeping empty subsequences.
4. For each line:
   - Replace every tab `"\t"` with 4 ASCII spaces `"    "`.
   - Strip trailing whitespace characters (`Character.isWhitespace` — includes ASCII space, NBSP `U+00A0`, etc.).
   - **Preserve** leading spaces and internal spaces.
5. Drop all leading empty lines (`lines.first == ""`).
6. Drop all trailing empty lines (`lines.last == ""`).
7. If no lines remain, return `""`.
8. Collapse any run of 2 or more consecutive empty lines into a single empty line `""`.
9. Join the remaining lines with `" ;; "`.

### 3.2 Decoding (`NotesCodec.notes(fromField field: String) -> String`)
1. If `field` is empty, return `""`.
2. Split `field` on literal `" ;; "` (`components(separatedBy: " ;; ")`) and join the resulting chunks with `"\n"`.

### 3.3 Edge Cases
- **Blank lines:** A single blank line between `"a"` and `"b"` encodes to `"a ;;  ;; b"` (an empty chunk between two separators) and decodes back to `"a\n\nb"`.
- **Whitespace-only lines:** `"a\n   \nb"` becomes `"a\n\nb"` after trailing-whitespace stripping, so it encodes to `"a ;;  ;; b"`.
- **Leading/trailing separators on decode:** `" ;; a"` decodes to `"\na"`, `"a ;; "` decodes to `"a\n"`, and `" ;; "` decodes to `"\n"`. Re-encoding those drops the leading/trailing blank lines (`"a"`, `"a"`, `""`).
- **Multiple empty chunks on decode:** `"a ;;  ;;  ;; b"` decodes to `"a\n\n\nb"` (all empty chunks preserved on decode; collapsed to `"a ;;  ;; b"` on re-encode).
- **Literal `" ;; "` inside user notes:** Not escaped. Encoding `"Wait ;; what"` produces `"Wait ;; what"`, which decodes as `"Wait\nwhat"` (two lines); see [§13.7](#13-open-questions).

---

## 4. Meta JSON (`ReminderMeta`)

*Swift references:* `ReminderMeta`, `WireMetaEncode`, `WireMetaDecode`, `LenientDecode`, `RepeatRule`, `Subtask` (`ios/WorkReminders/Shared/ReminderMeta.swift`).

### 4.1 Schema & Keys
A `ReminderMeta` JSON object has at most three optional keys:

| Key | JSON type | Presence on encode | Description |
|---|---|---|---|
| `"completedAt"` | `string` | Omitted when `nil` or `""` | Completion wall-clock timestamp `"yyyy-MM-dd HH:mm"` (only used in `completed.tsv`) |
| `"repeat"` | `object` | Omitted when `nil` | `{"every":<int >= 1>,"unit":"<unit>"}` |
| `"subtasks"` | `array` | Omitted when empty `[]` | Array of `{"done":<bool>,"id":"<string>","title":"<string>"}` |

### 4.2 Omitted-When-Empty Rules
- **`encodedField`:** Returns `""` (empty string, NOT `"{}"`) when `repeatRule == nil && subtasks.isEmpty && (completedAt == nil || completedAt == "")`.
- **`isEmpty` property:** Returns `repeatRule == nil && subtasks.isEmpty`. Intentionally ignores `completedAt` so active-reminder checks treat a `completedAt`-only metadata struct as having no active metadata, while `encodedField` still serializes `{"completedAt":"..."}`.

### 4.3 Exact Byte Format as Written
Written using UTF-8 compact JSON equivalent to Swift `JSONEncoder` with `outputFormatting = [.sortedKeys, .withoutEscapingSlashes]`:
- **No insignificant whitespace:** No spaces after `:` or `,`, no newlines.
- **Sorted keys** (lexicographical / Unicode code-point ascending) at **every** object level:
  - Top-level: `"completedAt"`, `"repeat"`, `"subtasks"`
  - `"repeat"` object: `"every"`, `"unit"`
  - Each subtask object: `"done"`, `"id"`, `"title"`
- **Forward slash `/`:** **Not** escaped (`/` is written as `/`, NOT `\/`).
- **String escaping:**
  - `"` → `\"`, `\` → `\\`
  - Control characters: `\b` (`U+0008`), `\f` (`U+000C`), `\n` (`U+000A`), `\r` (`U+000D`), `\t` (`U+0009`), and all other `U+0000`–`U+001F` as lowercase `\u00xx` (e.g. `\u0001`).
  - Raw tabs (`0x09`) and newlines (`0x0A`, `0x0D`) are therefore always escaped (`\t`, `\n`, `\r`) and never break the TSV line.
  - Non-ASCII Unicode characters (emoji, Persian/RTL, en-dash, etc.) are emitted as raw UTF-8 bytes, **not** `\uXXXX` escapes.
- **Numbers:** Base-10 integer literals with no decimal point or exponent (e.g. `1`, `2`).
- **Booleans:** `true` or `false`.
- **`completedAt`:** Plain JSON string formatted `"yyyy-MM-dd HH:mm"`.

Example with all three fields:
```json
{"completedAt":"2026-12-28 14:05","repeat":{"every":1,"unit":"week"},"subtasks":[{"done":false,"id":"k3j9x2","title":"Buy milk / bread"}]}
```

### 4.4 Decoding, Malformed Input & Unknown Keys (`ReminderMeta.decode`)
- **Empty string `""`:** Returns `.empty`.
- **Malformed JSON or non-object top-level JSON** (e.g. `"not json"`, `"{broken"`, `"[1,2,3]"`, `"null"`, `"123"`): Returns `.empty` (never throws or fails the line).
- **Per-field lenient decoding (`WireMetaDecode` + `LenientDecode`):** Each top-level key is decoded independently; an invalid value for one key does **not** discard valid sibling keys:
  - `"completedAt"`: non-string or `""` → `nil`.
  - `"repeat"`: non-object, missing `"unit"` or `"every"`, unknown `"unit"`, non-integer `"every"`, or `"every" < 1` → `nil`. If `"unit" == "weekday"` and `"every" >= 1`, `every` is normalized to `1`.
  - `"subtasks"`: if not an array → `[]`. If an array, each element is decoded leniently: malformed elements (missing `"id"`, `"title"`, or `"done"`, or wrong types) are skipped; decoded elements with `id.isEmpty || title.isEmpty` are filtered out; remaining elements keep their original array order.
- **Unknown keys:** Unknown keys at the top level, inside `"repeat"`, or inside a subtask object are **ignored on read**.
- **Survival across rewrite:** Unknown keys survive on disk only while the line is untouched. Any operation that re-encodes the line through `ReminderTSVLine.text` **drops** unknown keys because `ReminderMeta` does not retain them; see [§12](#12-versioning--forward-compatibility) and [§13.8](#13-open-questions).

---

## 5. Repeat Rules (`RepeatRule`)

*Swift references:* `RepeatRule` (`ios/WorkReminders/Shared/ReminderMeta.swift`).

### 5.1 Units & `every`
Valid `unit` strings: `"day"`, `"week"`, `"month"`, `"year"`, `"weekday"`.
- In programmatic construction (`RepeatRule(unit:every:)`): `every` is `1` when `unit == .weekday`, else `max(1, every)`.
- On JSON decode: `every` must be an integer `>= 1` (otherwise the `"repeat"` field is discarded as invalid); for `unit == .weekday`, any `every >= 1` is normalized to `1`.

### 5.2 `shortLabel` Strings

| `unit` | `every` | `shortLabel` |
|---|---|---|
| `weekday` | any | `"Weekdays"` |
| `day` | `1` | `"Daily"` |
| `day` | `n > 1` | `"Every <n> days"` |
| `week` | `1` | `"Weekly"` |
| `week` | `n > 1` | `"Every <n> weeks"` |
| `month` | `1` | `"Monthly"` |
| `month` | `n > 1` | `"Every <n> months"` |
| `year` | `1` | `"Yearly"` |
| `year` | `n > 1` | `"Every <n> years"` |

### 5.3 `nextDue(after due: Date, now: Date, calendar: Calendar) -> Date`
- **Calendar & Time Zone:** Uses the supplied `calendar` (in production code defaults to `Calendar.current`; see [§13.5](#13-open-questions)). For portable cross-platform semantics (and all `repeat.json` fixtures), use the **Gregorian** calendar in the target IANA time zone with **Saturday and Sunday** as weekend days (`en_US_POSIX` locale).
- **Anchor:** Always advances from the **original `due`** (never incrementally from intermediate clamped dates), so month-end and leap-day schedules never drift.
- **Strict inequality:** Returns the first occurrence **strictly after `now`** (`candidate > now`, **not** `>=`).
- **Minimum step:** `k` (or `step`) starts at `1`, so even when `due > now` (completing a future reminder early), it always advances by at least one interval past `due`.
- **Loop bound:** `maxSteps = 100_000`.

#### 5.3.1 `weekday` Mode
1. For `step` in `1...100_000`:
   - `candidate = calendar.date(byAdding: .day, value: step, to: due)` (preserving wall-clock hour and minute).
   - If `candidate > now` and `!calendar.isDateInWeekend(candidate)`, return `candidate`.
2. Fallback (if `due` is >100,000 days in the past): for `step` in `1...14`, return the first `calendar.date(byAdding: .day, value: step, to: now)` that is not in a weekend; else `now + 86_400` seconds.

#### 5.3.2 `day`, `week`, `month`, `year` Modes
Map `(unit, every)` to `(component, multiplier)`:
- `day` → `(.day, every)`
- `week` → `(.day, every * 7)`
- `month` → `(.month, every)`
- `year` → `(.year, every)`

1. For `k` in `1...100_000`:
   - `delta = k * multiplier` (stop if integer overflow).
   - `candidate = calendar.date(byAdding: component, value: delta, to: due)`.
   - If `candidate > now`, return `candidate`.
2. Fallback: `calendar.date(byAdding: component, value: multiplier, to: now) ?? (now + 86_400)`.

#### 5.3.3 Calendar Edge Cases
- **Month-end clamping (no drift):** Adding `k * every` months to `due` clamps the day-of-month to the last valid day of the target month while keeping the original `due` as anchor:
  - `2027-01-31 09:00` + 1 month → `2027-02-28 09:00`
  - `2027-01-31 09:00` + 2 months (when `now` is in March) → `2027-03-31 09:00`
  - `2028-01-31 09:00` + 1 month (leap year) → `2028-02-29 09:00`
- **Leap-day yearly (no drift):**
  - `2028-02-29 09:00` + 1 year → `2029-02-28 09:00`
  - `2028-02-29 09:00` + 4 years (when `now` is in 2031) → `2032-02-29 09:00`
- **DST transitions:** Adding calendar days/months/years preserves the **local wall-clock time** (`HH:mm`), so a `09:00` daily reminder stays at `09:00` across a 23-hour spring-forward day and a 25-hour fall-back day. (For nonexistent/ambiguous times right inside a DST transition hour such as `02:30`, see [§13.6](#13-open-questions).)

---

## 6. Mark Done Semantics

*Swift references:* `ReminderTSVLine.advancedForCompletion` (`ios/WorkReminders/Shared/ReminderTSV.swift`), `CompletedLog.entry` (`ios/WorkReminders/Shared/CompletedLog.swift`), `ReminderFileStore.completeKeepingSync` (`ios/WorkReminders/ReminderFileStore.swift`), `ReminderStore.completeKeeping` (`WorkReminders.swift`).

Let `target` be the fresh `ReminderTSVLine` read from `reminders.tsv` for `id`, and `now` be the completion timestamp.

### 6.1 Repeating vs Non-Repeating
A reminder advances on completion **if and only if** `target.meta.repeatRule != nil` **and** `ReminderTSVLine.parseDue(target.due) != nil`. (A repeating reminder whose `due` is `"someday"`, `""`, or free text cannot advance and is treated as non-repeating.)

- **Non-repeating (or repeating without a parseable due date):**
  - Active `reminders.tsv`: the line is **removed** (`removeReminder`).
- **Repeating with a parseable due date (`advancedForCompletion(now:calendar:)`):**
  - Active `reminders.tsv`: the line is **replaced in place** (keeping its line index in the file) with:
    - `id`, `title`, `notesField`: unchanged.
    - `due`: `formatDue(rule.nextDue(after: currentDue, now: now, calendar: calendar))`.
    - `meta.repeatRule`: unchanged.
    - `meta.subtasks`: same order, `id`, and `title`, with every subtask's `done` reset to `false`.
    - `meta.completedAt`: `nil`.

### 6.2 When "Keep Completed" Is Enabled
1. Build a snapshot of the **pre-advance** `target` via `CompletedLog.entry(for: target, completedAt: now)`:
   - Keeps `id`, original (old) `due`, `title`, `notesField`, and `subtasks` with their exact `done` states at completion time.
   - Drops `repeatRule` (`nil`).
   - Sets `completedAt = formatDue(now)`.
2. **Write order:** Append the snapshot to `completed.tsv` **first**, then update (advance) or remove the line in `reminders.tsv` **second**. If the second write fails or the reminder disappeared concurrently, perform a best-effort removal of the appended line from `completed.tsv`.
3. Clear `notified` entries for `id` (desktop).

---

## 7. Subtasks

*Swift references:* `Subtask` (`ios/WorkReminders/Shared/ReminderMeta.swift`), `ReminderTSVLine.togglingSubtask` & `settingSubtask` (`ios/WorkReminders/Shared/ReminderTSV.swift`).

- **Structure:** Flat, **one level only** (no nested subtasks). Stored in order inside `meta.subtasks`. Each subtask has:
  - `id: String` (non-empty)
  - `title: String` (non-empty; sanitized via `ReminderLine.sanitizeField` when edited in the composer)
  - `done: Bool` (default `false`)
- **ID generation (`Subtask.makeID(existing:)`):** 6 characters uniformly chosen from lowercase ASCII alphanumeric `a-z0-9`, retrying until not in `existing`.
- **Toggle (`togglingSubtask(id:)`):** Finds the first subtask with `subtask.id == id`, flips `done = !done`, and returns the updated `ReminderTSVLine` (preserving all other fields, subtask order, notes, and repeat rule). Returns `nil` if `id` is not found.
- **Set (`settingSubtask(id:done:)`):** Finds the first subtask with `subtask.id == id`, sets `subtask.done = done` (idempotent when already equal), and returns the updated `ReminderTSVLine`. Returns `nil` if `id` is not found.
- **Ordering:** Subtasks preserve their exact array order in JSON; apps never re-sort subtasks on toggle or save.

---

## 8. Completed Log (`CompletedLog`)

*Swift references:* `CompletedLog`, `CompletedEntry` (`ios/WorkReminders/Shared/CompletedLog.swift`).

### 8.1 Entry Format (`CompletedLog.entry(for:completedAt:)`)
Uses the exact same TSV v2 line format as `reminders.tsv`, with `meta.completedAt` set to `formatDue(completedAt)` (`"yyyy-MM-dd HH:mm"`), `meta.repeatRule = nil`, and `meta.subtasks` copied verbatim. Because `completedAt` is non-empty, a completed line always has 5 tab-separated fields (with an empty 4th field `\t\t` if `notesField` is empty).

### 8.2 Appending (`CompletedLog.appending(_ entryLine:to text:)`)
Splits `text` via `CompletedLog.splitLines`, appends `entryLine` at the end, and returns `lines.joined(separator: "\n") + "\n"`.

### 8.3 Removing (`CompletedLog.removing(exactLine:from text:)`)
Splits `text` via `CompletedLog.splitLines` and searches for the **first** line equal to `exactLine`:
- If not found: returns `(text: text, removed: false)` with `text` returned unchanged.
- If found: removes only that first occurrence and returns `(text: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n", removed: true)`.

### 8.4 Listing & Ordering (`CompletedLog.entries(in text:)`)
1. Splits `text` via `CompletedLog.splitLines`, keeping each line's 0-based `index`.
2. Skips lines where `ReminderTSVLine(line:)` returns `nil`.
3. Parses `completedAt = tsv.meta.completedAt.flatMap(ReminderTSVLine.parseDue)`.
4. Sorts entries:
   - Parseable `completedAt` comes **before** `nil` `completedAt`.
   - When both have parseable `completedAt`: newer timestamp first (`l > r`); ties broken by **later file index first** (`lhs.index > rhs.index`, i.e., more recently appended first).
   - When both have `nil` `completedAt`: later file index first (`lhs.index > rhs.index`).

### 8.5 Restoring (`CompletedLog.restoredLine(from entry:existingIDs:)`)
Builds an active `reminders.tsv` line from a completed `ReminderTSVLine`:
- **ID collision rule:** If `!entry.id.isEmpty && !existingIDs.contains(entry.id)`, reuse `entry.id`. Otherwise (e.g. a repeating reminder still occupies that `id` in `reminders.tsv`), generate a new ID with `ReminderLine.makeID(title: entry.title, existingIDs: existingIDs)`.
- Strips `completedAt` (`restoredMeta.completedAt = nil`).
- Preserves `due`, `title`, `notesField`, `meta.subtasks`, and `meta.repeatRule` (which is `nil` for standard completed snapshots).
- Encodes via `ReminderTSVLine.text`.

### 8.6 Merging (`CompletedLog.merging(folder:device:)`)
Computes the ordered union of non-empty lines, deduplicating by **exact line string**:
1. Iterate `CompletedLog.splitLines(folder)` skipping empty lines; append each line if not yet in `seen`.
2. Iterate `CompletedLog.splitLines(device)` skipping empty lines; append each line if not yet in `seen`.
3. Return `""` if empty, else `result.joined(separator: "\n") + "\n"`.
- Distinct completed occurrences of a repeating reminder share the same `id` but have different `due`/`completedAt`, so exact-line deduplication preserves both.

---

## 9. Active File Merge & Edit Helpers

*Swift references:* `mergeReminderTexts`, `sameReminders`, `removeReminder`, `reinsert`, `appendReminder`, `replaceReminder`, `mutateReminderLine` (`ios/WorkReminders/ReminderCore.swift`).

### 9.1 `mergeReminderTexts(folder:device:) -> (text: String, addedFromDevice: Int)`
Combines a folder copy (authoritative) and a device copy:
1. Start `resultLines = ReminderParser.splitLines(folder)` (every line from `folder` is kept verbatim in its original order, including blank or non-standard lines).
2. Seed two sets from `folder`:
   - `existingIDs`: `firstField(of: line)` for every line in `folder` where `firstField` is non-empty (even if the line is otherwise malformed).
   - `existingContents`: for every valid `ReminderTSVLine(line:)` in `folder`, add content key `(due: tsv.due, title: tsv.title, details: tsv.notesField, meta: tsv.meta.encodedField)`. Note that `meta` is canonicalized JSON and 3-field vs empty-4th-field lines both have `details == ""`.
3. Iterate `line` in `ReminderParser.splitLines(device)`:
   - If `ReminderTSVLine(line: line)` is `nil`, skip it (invalid/blank device lines are dropped).
   - Compute `contentKey = (tsv.due, tsv.title, tsv.notesField, tsv.meta.encodedField)`.
   - If `existingIDs.contains(tsv.id)` **or** `existingContents.contains(contentKey)`, skip it (**folder wins** on ID conflict; identical content under another ID is deduplicated).
   - Otherwise, append raw `line` verbatim to `resultLines`, insert `tsv.id` into `existingIDs`, insert `contentKey` into `existingContents` (preventing duplicates within `device` too), and increment `addedFromDevice`.
4. Return `text = resultLines.isEmpty ? "" : resultLines.joined(separator: "\n") + "\n"` and `addedFromDevice`.

### 9.2 `sameReminders(_ a: String, _ b: String) -> Bool`
Computes the set of canonical tuples `(id, due, title, details: notesField, meta: meta.encodedField)` across all valid `ReminderTSVLine`s in `a` and `b`, and checks set equality. Ignores line order, CRLF vs LF, invalid/blank lines, duplicate identical lines, trailing empty 4th tabs, and non-canonical JSON key ordering/spacing in `meta`.

### 9.3 File Edit Helpers
All operate on `ReminderParser.splitLines(text)` matching by `firstField(of: line) == id`:
- `removeReminder(id:from:)`: removes the first line whose first tab-field equals `id`; returns `(text, removedLine, index)` or `nil` if absent. Empty result returns `""`.
- `reinsert(line:at:into:)`: if `firstField(of: line)` is non-empty and already present in `text`, returns `text` unchanged; otherwise inserts `line` at `min(max(0, index), lines.count)` and joins with `"\n" + "\n"`.
- `appendReminder(line:to:)`: appends `line` to `splitLines(text)` and returns `lines.joined(separator: "\n") + "\n"`.
- `replaceReminder(id:with:in:)`: replaces the first line matching `id` in place; returns `nil` if absent.
- `mutateReminderLine(id:in:transform:)`: parses the first line matching `id` as `ReminderTSVLine`, passes it to `transform`, and replaces it in place with `updated.text`; returns `(text, oldLine, newLine)` or `nil`.

---

## 10. `notified` File

*Swift references:* `NotifiedEntries`, `ReminderStore.parseNotified`, `appendNotified`, `clearNotified`, `mutate`, `update`, `delete`, `completeKeeping` (`WorkReminders.swift`).

### 10.1 Format
Plain UTF-8 LF-delimited text file where each non-empty line is either:
- **Current format:** `id\tdueRaw` (`NotifiedEntries.key(id:dueRaw:)`)
- **Legacy format:** bare `id` (no tab)

Empty lines are ignored on parse (`Set(splitLines(text).filter { !$0.isEmpty })`).

### 10.2 Matching (`NotifiedEntries.matches(id:dueRaw:in:)`)
A reminder `(id, dueRaw)` counts as already notified iff the set contains `"\(id)\t\(dueRaw)"` **or** bare `id`.
- A legacy bare `id` entry suppresses alerts for that `id` regardless of `dueRaw`.
- An `id\tdueRaw` entry suppresses alerts only for that specific `dueRaw`; if the reminder's due date changes (e.g. edited externally), the new `dueRaw` does not match and will notify again.

### 10.3 Ownership (`NotifiedEntries.belongsTo(id:line:)`)
A line belongs to `id` iff `line == id` **or** the substring before the first `"\t"` equals `id`.

### 10.4 Appending & Clearing
- **Appending (`appendNotified(id:dueRaw:)`):** Appends `"\(id)\t\(dueRaw)\n"` to the end of the file (prepending `"\n"` first if the existing file is non-empty and does not end with `"\n"`).
- **Clearing (`clearNotified(id:)`):** Removes every line for which `NotifiedEntries.belongsTo(id:line:)` is true (clearing both legacy bare `id` and all `id\tdue` lines for that `id`). If all lines are removed, writes `""`; otherwise writes `kept.joined(separator: "\n") + "\n"`. If no lines matched, does not rewrite the file.
- **When cleared:**
  - When a reminder is **deleted** or **marked done** (including `completeKeeping` for both non-repeating and repeating reminders).
  - When a reminder is **edited** (`update`) or **mutated** (`mutate`) and its `due` field changed (`oldDue != newDue`) — edits that keep the same `due` preserve `notified` entries.

---

## 11. Markdown Block Grammar (`MDParser`)

*Swift references:* `MDParser`, `MDBlock`, `MDListKind`, `MDListItem`, `MDTable`, `MDAlignment` (`ios/WorkReminders/Shared/Markdown.swift`); inline rendering in `MDInlineFormatter` (`ios/WorkReminders/SharedUI/MarkdownNotesView.swift`).

`MDParser` is a **block-only** parser. Inline markdown (`**bold**`, `_italic_`, `` `code` ``, `[text](url)`, bare `http(s)://` auto-linking) is **not** parsed by `MDParser` — block text strings are kept raw and styled at UI render time (`MDInlineFormatter` using `AttributedString(markdown:options:)` with `.inlineOnlyPreservingWhitespace` plus `NSDataDetector` for bare HTTP(S) URLs).

### 11.1 Preprocessing & Indentation Helpers
1. Empty input `""` returns `[]`.
2. Normalize `\r\n` → `\n`, then `\r` → `\n`.
3. Split on `"\n"` keeping empty subsequences.
4. `isBlank(line)`: `true` iff every character satisfies Unicode `isWhitespace`.
5. `leadingIndent(line)`: scans from start, adding `1` per ASCII space `" "` and `4` per ASCII tab `"\t"` (literal +4, not tab-stop aligned), stopping at the first other character.
6. `stripIndent(line, columns)`: removes up to `columns` columns from the start; if a `"\t"` exceeds `remaining` (`1...3`), replaces that tab with `4 - remaining` ASCII spaces and stops.

### 11.2 Block Dispatch Order
At each non-blank line `i`, `parseBlocks` tries block constructs in **strict priority order** (the same predicate `startsBlock` also terminates an open paragraph):

1. Fenced code block (`parseFenceOpen`)
2. ATX heading (`parseHeading`)
3. GFM table (`parseTable`, inspecting `lines[i]` and `lines[i + 1]`)
4. Horizontal rule (`isHorizontalRule`)
5. Block quote (`isQuoteLine`)
6. List (`parseListMarker`)
7. Legacy command line (`parseLegacyCommand`)
8. Standalone image line (`parseImageLine`)
9. Paragraph (fallback)

#### 11.2.1 Fenced Code Block
- **Open:** `leadingIndent <= 3`; after stripping leading ASCII spaces, starts with `>= 3` backticks (`` ` ``) or `>= 3` tildes (`~`).
  - Backtick fences **reject** any info string (remainder of opening line) containing a backtick `` ` `` (tilde fences allow backticks/tildes).
  - `language`: remainder trimmed of whitespace (`CharacterSet.whitespaces`); `null` if empty (preserves the entire trimmed info string, including spaces).
- **Close:** `leadingIndent <= 3`; after stripping leading ASCII spaces, starts with `>= open.count` of the same fence character, followed solely by whitespace (`allSatisfy(\.isWhitespace)`).
- **Body:** Consumes lines until a closing fence or EOF (unclosed fences extend to EOF). If `open.indent > 0`, each body line has up to `open.indent` columns stripped via `stripIndent`. Body lines are joined with `"\n"`.

#### 11.2.2 ATX Heading
- `leadingIndent <= 3`; after stripping leading ASCII spaces, starts with 1 to 6 `#` characters.
- Must be followed by end-of-line, `" "`, or `"\t"` (`#tag` and `####### seven` are paragraphs).
- `text`: remainder trimmed of whitespace (`CharacterSet.whitespaces`).
- **Optional closing `#`s:** If `text` ends with `#`, drop all trailing `#` characters; if the remaining prefix is empty or ends with `" "` or `"\t"`, replace `text` with that prefix trimmed of whitespace. Otherwise (e.g. `## C#`), keep the trailing `#`.

#### 11.2.3 GFM Table
- Requires at least 2 lines (`headerLine` at `i`, `delimiterLine` at `i + 1`). Both must contain `"|"`.
- **`splitTableCells(line)`:**
  1. Trim leading/trailing whitespace (`CharacterSet.whitespaces`).
  2. Drop one leading `"|"` if present.
  3. Drop one trailing `"|"` if present **and** the string does not end with `"\\|"`.
  4. Scan left-to-right: `\|` appends literal `|`; `\x` (for any other `x`) appends `\x`; trailing lone `\` appends `\`; unescaped `|` ends the current cell.
  5. Trim each cell with `.whitespaces`.
- **Delimiter line (`parseTableAlignments`):** Every cell from `splitTableCells(delimiterLine)` must be non-empty, with optional leading `:` and/or optional trailing `:`, and a non-empty core consisting solely of `"-"` (at least 1 `-`).
  - Both leading and trailing `:` → `"center"`
  - Trailing `:` only → `"trailing"`
  - Leading `:` only or neither → `"leading"`
- **Header match:** `headers.count == alignments.count && !headers.isEmpty`.
- **Body rows:** Subsequent lines while `!isBlank(line) && line.contains("|")` and NOT (`parseFenceOpen`, `parseHeading`, `isHorizontalRule`, `isQuoteLine`). Each row's cell array is padded with `""` if shorter than `headers.count` or truncated if longer. A table may have `0` body rows.

#### 11.2.4 Horizontal Rule
- `leadingIndent <= 3`.
- Trim leading/trailing whitespace (`CharacterSet.whitespaces`).
- First character must be `-`, `*`, or `_`. Every character in the trimmed string must be that same marker character, `" "`, or `"\t"`, with at least `3` occurrences of the marker.

#### 11.2.5 Block Quote
- **Line test:** `leadingIndent <= 3`, first non-space character is `>`.
- Consumes all consecutive quote lines (no lazy continuation).
- Strips leading spaces, the `>`, and at most one ASCII space `" "` immediately following `>` (a tab after `>` is not stripped).
- Recursively parses the stripped lines with `parseBlocks`. (A lone `>` produces `.quote([])`.)

#### 11.2.6 Lists
- **Marker (`parseListMarker`):**
  - First rejects if `isHorizontalRule(line)` is true.
  - Computes `indent = leadingIndent(line)` (note: no `<= 3` cap; see [§13.12](#13-open-questions)) and `rest = stripIndent(line, columns: indent)`.
  - **Unordered:** starts with `-`, `*`, or `+`, followed by `" "` or `"\t"`.
  - **Ordered:** starts with 1 to 9 ASCII digits (`0`–`9`), followed by `.` or `)`, followed by `" "` or `"\t"`.
  - `content`: remainder after marker + single space/tab, trimmed of `.whitespaces`.
  - **Task prefix (`extractTaskPrefix`):** applies to both unordered and ordered items. If `content` starts with `"[ ]"`, `"[x]"`, or `"[X]"` and either ends right after `"]"` (`text = ""`) or is followed by `" "` or `"\t"` (`text` = remainder trimmed of `.whitespaces`), sets `isTask = true`, `isChecked = (mark != " ")`.
- **Grouping & Nesting (`parseList`):**
  - `baseIndent = firstMarker.indent`, `ordered = firstMarker.isOrdered`, `start = firstMarker.startNumber` (if ordered).
  - Sibling items continue the list when `marker.isOrdered == ordered` and `baseIndent <= marker.indent < baseIndent + 2`. Different unordered markers (`-`/`*`/`+`) or ordered delimiters (`.`/`)`) stay in the same list.
  - Blank lines between items are skipped if the next non-blank line is a compatible sibling marker.
  - **Child lines:** Lines after an item with `leadingIndent >= baseIndent + 2` (plus intermediate blank lines if followed by a line with `leadingIndent >= baseIndent + 2`) are collected, dedented by the minimum `leadingIndent` among non-blank child lines, and recursively parsed via `parseBlocks`.
  - Non-blank lines indented `< baseIndent + 2` that are not compatible sibling markers end the list (no lazy paragraph continuation).

#### 11.2.7 Legacy Command Line
- Trim leading/trailing whitespace (`CharacterSet.whitespaces`).
- Must have `count >= 3`, start with `` ` ``, end with `` ` ``, and the inner substring (kept untrimmed!) must be non-empty and contain no `` ` ``.

#### 11.2.8 Standalone Image Line
- Trim leading/trailing whitespace (`CharacterSet.whitespaces`).
- Must start with `"!["` and end with `")"`.
- Split the inner body on the **first** `"]("` into `alt` and `urlString` (with `urlString` trimmed of `.whitespaces`).
- Reject if `alt` contains `"]"`, `urlString` contains `")"`, or `urlString` is empty.
- Parse `urlString` as a URL: `scheme` (case-insensitive) must be `"http"` or `"https"` and `host` must be non-empty.

#### 11.2.9 Paragraph
- Consumes the current line and every subsequent line until a blank line, EOF, or a line where `startsBlock` returns `true`. Each line is kept verbatim (no trimming) in `lines: [String]`.

### 11.3 `codeCommands(in blocks:)`
Pre-order depth-first traversal over `blocks`:
- `.command(cmd)` → append `cmd`.
- `.codeBlock(_, code)` → append `code` if `!code.isEmpty`.
- `.quote(inner)` → recurse into `inner`.
- `.list(_, items)` → for each item, recurse into `item.children`.
- All other blocks (`.heading`, `.paragraph`, `.rule`, `.table`, `.image`) → ignored (inline code is never collected).

### 11.4 Canonical JSON Shape for Fixtures (`markdown.json`)
Every `MDBlock` maps to a JSON object discriminated by `"type"`:

| `MDBlock` case | Canonical JSON object |
|---|---|
| `.heading(level, text)` | `{"type": "heading", "level": 2, "text": "Title"}` |
| `.paragraph(lines)` | `{"type": "paragraph", "lines": ["Line 1", "Line 2"]}` |
| `.command(cmd)` | `{"type": "command", "command": "echo hi"}` |
| `.codeBlock(language, code)` | `{"type": "codeBlock", "language": "swift" \| null, "code": "..."}` |
| `.list(kind, items)` | `{"type": "list", "ordered": false, "start": null, "items": [...]}` or `{"type": "list", "ordered": true, "start": 3, "items": [...]}` |
| `.quote(blocks)` | `{"type": "quote", "blocks": [...]}` |
| `.rule` | `{"type": "rule"}` |
| `.table(table)` | `{"type": "table", "headers": [...], "alignments": ["leading"\|"center"\|"trailing"], "rows": [[...]]}` |
| `.image(alt, url)` | `{"type": "image", "alt": "Diagram", "url": "https://..."}` |

Each element of `list.items` (`MDListItem`) has shape:
```json
{"text": "Item text", "isTask": false, "isChecked": false, "children": []}
```

---

## 12. Versioning & Forward Compatibility

*Swift references:* `ReminderTSVLine` (`ios/WorkReminders/Shared/ReminderTSV.swift`), `ReminderMeta` (`ios/WorkReminders/Shared/ReminderMeta.swift`), `ReminderCore.swift`.

To allow older apps to coexist safely with newer format versions (such as planned v3):
1. **Untouched lines are never rewritten:** Targeted edits (`removeReminder`, `replaceReminder`, `mutateReminderLine`, `appendReminder`) only modify the target line and write every other line back verbatim.
2. **Extra TSV columns (column 6+):** `ReminderTSVLine(line:)` accepts lines with `fields.count >= 6` without failing (ignores extra columns on read).
3. **Unknown JSON keys in `meta`:** `ReminderMeta.decode` ignores unknown top-level keys, unknown keys inside `"repeat"`, and unknown keys inside subtask objects, while still decoding all known fields.
4. **Unknown values inside known `meta` keys:** `LenientDecode` ensures an unknown `repeat.unit` or malformed subtask element only drops that field/element instead of discarding the entire `meta` object or the entire reminder line.
5. **Current rewrite caveat:** Today in Swift, rewriting a line through `ReminderTSVLine.text` drops any unknown meta keys and any 6th+ TSV columns on *that* rewritten line (see [§13.8](#13-open-questions)). New implementations should keep this limitation in mind until format v3 defines preservation rules.

---

## 13. Open Questions

The items below reflect **actual current Swift behaviour** that appears ambiguous, platform-dependent, or potentially buggy. They are intentionally excluded from the "must pass" fixture set until resolved across all implementations.

1. **UTF-8 BOM (`U+FEFF`) on read:**
   - *Input:* `"\u{FEFF}id-1\t2026-12-23 09:00\tTask\n"`
   - *Current Swift output:* `ReminderParser.parseReminders` produces `id = "\u{FEFF}id-1"` (BOM is not stripped by `String(contentsOf:encoding:.utf8)`).
   - *Question:* Should readers strip a leading UTF-8 BOM (important on Windows where editors sometimes write UTF-8 BOM)?

2. **CRLF handling discrepancy in Mac `ReminderStore.splitLines`:**
   - *Input:* `"a\t2026-12-23 09:00\tOne\r\nb\t2026-12-23 10:00\tTwo\r\n"`
   - *Current Swift output:* `ReminderParser.splitLines` (`ReminderCore.swift`) and `CompletedLog.splitLines` (`CompletedLog.swift`) split on `"\n"` and `"\r\n"` → 2 lines. `ReminderStore.splitLines` (`WorkReminders.swift:911`) uses `split(separator: "\n")`, which in Swift does **not** match the `"\r\n"` grapheme cluster → 1 line containing `"\r\n"`. Neither splits on standalone `"\r"`.
   - *Question:* Should `WorkReminders.swift` be aligned with `ReminderParser.splitLines`, and should standalone `"\r"` also be treated as a line ending?

3. **Lenient `DateFormatter` on invalid calendar dates and unpadded digits:**
   - *Input:* `"2026-02-30 10:00"` and `"2026-1-5 9:00"`
   - *Current Swift output:* `Format.parseDue("2026-02-30 10:00")` returns `2026-03-02 10:00` (rolls over!); `Format.parseDue("2026-1-5 9:00")` returns `2026-01-05 09:00`. (`Format.parseDue("2025-99-99")` returns `nil`.)
   - *Question:* Should the cross-platform contract strictly require exact `^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$` with valid calendar dates (matching Kotlin `java.time.LocalDateTime` strict parsing), rejecting `"2026-02-30 10:00"` and `"2026-1-5 9:00"`?

4. **Empty `due` field (`id\t\ttitle`):**
   - *Input:* `"id-1\t\tEmpty due"`
   - *Current Swift output:* `ReminderTSVLine(line:)` accepts it (`due == ""`), `dueDate == nil`, and `Reminder.isDue` evaluates `"" <= nowRaw` → `true` (appears as **Due**!). By contrast, `ReminderLine.make` replaces empty `dueRaw` with `"someday"`.
   - *Question:* Should an empty `due` field be treated as `"someday"` (not due) or remain as-is?

5. **Locale- and calendar-dependent `RepeatRule.nextDue` default (`Calendar.current`):**
   - *Input:* `RepeatRule(unit: .weekday, every: 1)` on `2026-12-24 10:00` (Thursday) with `now = 2026-12-24 10:00`.
   - *Current Swift output:* With `en_US_POSIX` (`Sat`/`Sun` weekend) → `2026-12-25 10:00` (Friday). With `fa_IR` (`Fri`-only weekend) → `2026-12-26 10:00` (Saturday). With `ar_SA` (`Fri`/`Sat` weekend) → `2026-12-27 10:00` (Sunday). Also `advancedForCompletion` parses/formats `due` with hardcoded `.gregorian` + local TZ even if a non-Gregorian `Calendar.current` is active or a different `calendar` is passed.
   - *Question:* Should `RepeatRule.nextDue` always pin `.gregorian` + Monday–Friday (`Sat`/`Sun` weekend), or should "Weekdays" intentionally follow the user's locale weekend?

6. **Nonexistent / ambiguous local times during DST transitions:**
   - *Input:* `due = "2026-03-28 02:30"`, `rule = {unit: "day", every: 1}`, `now = "2026-03-28 02:30"`, `timeZone = "Europe/Berlin"` (clocks jump `02:00 → 03:00` on `2026-03-29`).
   - *Current Swift output:* `nextDue` returns `2026-03-29 03:30` (+1 day shifts forward by 1 hour), and `k = 2` from the same anchor returns `2026-03-30 02:30`. On fall-back (`2026-10-25 02:30` in `Europe/Berlin`), `DateFormatter` resolves to the first (CEST, `+02:00`) occurrence (`1792891800`).
   - *Question:* Should the spec mandate Foundation's gap/fold resolution across Kotlin (`ZonedDateTime`) and Blood, or leave transition-hour wall-clock times platform-defined?

7. **Literal `" ;; "` inside user notes:**
   - *Input:* `notes = "Wait ;; what"`
   - *Current Swift output:* `NotesCodec.field(fromNotes:)` returns `"Wait ;; what"`, and `NotesCodec.notes(fromField:)` splits it into `"Wait\nwhat"` (two lines).
   - *Question:* Should `" ;; "` stay unescaped (current v2 behaviour) or get an escaping scheme in a future format version?

8. **Unknown `ReminderMeta` keys and 6th+ TSV columns dropped on line rewrite:**
   - *Input:* `id-1\t2026-12-24 09:00\tTask\t\t{"futureKey":1,"repeat":{"every":1,"unit":"day"}}`
   - *Current Swift output:* `ReminderTSVLine(line:)` parses `repeat` cleanly, but calling `.text` (e.g. after toggling a subtask or advancing repeat) outputs `id-1\t2026-12-24 09:00\tTask\t\t{"repeat":{"every":1,"unit":"day"}}` — dropping `"futureKey"`.
   - *Question:* Should v2/v3 readers preserve unknown JSON keys round-trip when mutating a line?

9. **`ReminderLine.make` `completedAt` stripping mismatch between iOS and Mac:**
   - *Input:* `ReminderLine.make(id: "t1", dueRaw: "2026-12-28 10:00", title: "Task", notes: "", meta: ReminderMeta(completedAt: "2026-12-28 14:05"))`
   - *Current Swift output:* `ReminderCore.swift` strips `completedAt` → `"t1\t2026-12-28 10:00\tTask"`. `WorkReminders.swift:318` does **not** strip `completedAt` → `"t1\t2026-12-28 10:00\tTask\t\t{\"completedAt\":\"2026-12-28 14:05\"}"`.
   - *Question:* Should `WorkReminders.swift` be aligned with `ReminderCore.swift` (stripping `completedAt`)?

10. **Legacy `ReminderParser.parseDetails` vs `MDParser.parse` on empty backticks and indented commands:**
    - *Input:* `"``"` and `"  `cmd`"`
    - *Current Swift output:* `ReminderParser.parseDetails("``")` → `[.code("")]`; `MDParser.parse("``")` → `[.paragraph(["``"])]`. `ReminderParser.parseDetails("  `cmd`")` → `[.text("  `cmd`")]`; `MDParser.parse("  `cmd`")` → `[.command("cmd")]`.
    - *Question:* Will Kotlin/Blood omit legacy `parseDetails` completely and rely solely on `MDParser`?

11. **Standalone image URL validation (`MDParser.parseImageLine`):**
    - *Input:* `"![alt](https://example.com/a b.png)"` or `"![alt](https://example.com/تست.png)"`
    - *Current Swift output:* Depends on Foundation's `URL(string:)` (which on macOS 14+/iOS 17+ auto-percent-encodes some characters under RFC 3986/WHATWG parsing, whereas older Foundation and `java.net.URI` reject unencoded spaces).
    - *Question:* Should the spec define an explicit ASCII/no-whitespace URL rule for `parseImageLine`?

12. **Minor `MDParser` edge cases (list indent, multi-blank list lookahead, table body stops):**
    - *Input A:* `"    - item"` (4 leading spaces at top level) → `MDParser.parse` produces `.list(kind: .unordered, items: [MDListItem(text: "item")])` because `parseListMarker` does not enforce `indent <= 3`.
    - *Input B:* `"- a\n\n\n- b"` (2 blank lines between items) → `MDParser.parse` produces a **single** `.list` with 2 items (despite a code comment saying "a single blank line").
    - *Input C:* `"| a | b |\n| - | - |\n- x | y"` → `MDParser.parse` absorbs `"- x | y"` as a table row because the table body loop checks fence/heading/rule/quote but not list/command/image.
    - *Question:* Are all three intentional to preserve across ports, or should any be tightened?

13. **`notified` file sharing across desktop platforms:**
    - *Current state:* Only the Mac app (`WorkReminders.swift`) reads and writes `notified`; iOS ignores it completely.
    - *Question:* Should the Windows (Blood) app share the `notified` file in the sync folder (meaning dismissing/notifying on Mac suppresses Windows too), or keep a local per-machine `notified` file?
