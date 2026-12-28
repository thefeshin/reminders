# Work Reminders — Shared Data Format Specification (v2)

This document specifies the on-disk file formats, data codecs, repeat math, completion/merge semantics, and markdown block grammar used by Work Reminders. It is the language-neutral contract shared by all implementations (Swift on macOS/iOS, Kotlin on Android, Blood on Windows). All implementations **must** read and write byte-identical files and pass the golden fixtures in [`spec/fixtures/`](../spec/fixtures/README.md).

### Changelog
- **v2 (2026-12-29):** Resolved all open format questions (backward-compatible v2): normative UTF-8 BOM stripping and `\r\n`/`\r`/`\n` line splitting; strict Gregorian `yyyy-MM-dd HH:mm` due parsing (invalid/unpadded strings become never-due free text); empty due normalized to `"someday"`; optional `"weekend"` ISO weekday array on `unit:"weekday"` repeat rules (Gregorian calendar, locale-independent); normative DST gap/fold resolution; round-trip preservation of unknown top-level `meta` keys and 6th+ TSV columns; Mac `ReminderLine.make` strips `completedAt`; `MDParser` declared sole canonical parser with explicit HTTP(S) image URL validation and normative edge cases; `notified` declared Mac-only in the shared folder.
- **v2 (initial):** Added markdown notes (`NotesCodec`), 5th-column JSON `meta` (`repeat`, `subtasks`, `completedAt`), `completed.tsv`, and `MDParser` block grammar.

---

## 1. Files & Container Rules

*Swift references:* `ReminderFileStore` (`ios/WorkReminders/ReminderFileStore.swift`), `ReminderTSVLine.splitLines` (`ios/WorkReminders/Shared/ReminderTSV.swift`), `ReminderParser.splitLines` (`ios/WorkReminders/ReminderCore.swift`), `CompletedLog.splitLines` (`ios/WorkReminders/Shared/CompletedLog.swift`), `ReminderStore` (`WorkReminders.swift`).

### 1.1 Filenames
All shared files live directly inside the user's configured sync/data folder:

| File | Purpose | Used by |
|---|---|---|
| `reminders.tsv` | Active reminders (TSV v2) | Mac, iOS, Android, Windows |
| `completed.tsv` | Append-only log of completed reminders (TSV v2 with `completedAt`) | Mac, iOS, Android, Windows |
| `notified` | Mac-only deduplication ledger of reminders that already fired a local alert | **Mac only** (see [§10](#10-notified-file-mac-only)) |

### 1.2 Encoding & BOM
- **Written:** UTF-8, **never** with a BOM (`Data(text.utf8)`).
- **Read:** UTF-8. Every reader **must** strip at most one leading UTF-8 BOM (`U+FEFF`, bytes `EF BB BF`) from `reminders.tsv`, `completed.tsv`, and `notified` before splitting lines. If a file begins with two consecutive `U+FEFF` scalars, only the first is stripped. If a file contains invalid UTF-8 bytes, reads fail and writes are aborted so the original bytes are never overwritten.

### 1.3 Line Endings & Trailing Newline
- **Written:** Always Unix LF (`\n`, `0x0A`).
  - When a file contains one or more lines: `lines.joined(separator: "\n") + "\n"` (single trailing LF).
  - When a file contains zero lines (e.g. after removing the last reminder or clearing completed): empty string `""` (0 bytes, no trailing newline).
- **Read (`ReminderTSVLine.splitLines`):**
  1. Strip at most one leading `U+FEFF` scalar.
  2. If empty after BOM stripping, return `[]`.
  3. Split on CRLF (`\r\n`), standalone CR (`\r`), and LF (`\n`). A `\r\n` sequence is a single line break (never two).
  4. A single final line terminator (`\r\n`, `\r`, or `\n`) ends the last line and does **not** produce an extra trailing `""` element.
  - Empty input `""` or BOM-only `"\u{FEFF}"` yields `[]`.
  - Input `"\n"`, `"\r\n"`, or `"\r"` yields `[""]` (one blank line).
  - Input without a trailing newline (`"a\nb"`, `"a\r\nb"`, `"a\rb"`) yields `["a", "b"]`.
  - Input with a blank line at the end (`"a\nb\n\n"`) yields `["a", "b", ""]`.

### 1.4 Blank Lines, Comments & Unknown/Garbage Lines
- **Comments:** There is **no** comment syntax. Lines beginning with `#` are parsed like any other line (if they contain 3+ tab-separated fields with non-empty field 0 and field 2, they parse as a reminder; otherwise they fail parsing and are ignored on read).
- **On parse (`ReminderParser.parseReminders`, `CompletedLog.entries`):** Blank lines and malformed lines (fewer than 3 tab-separated fields, empty `id`, or empty `title`) are silently skipped.
- **On targeted edits (`removeReminder`, `reinsert`, `appendReminder`, `replaceReminder`, `mutateReminderLine`, `CompletedLog.appending`, `CompletedLog.removing`):** Untouched lines — including blank lines, malformed lines, or lines with extra columns — are preserved **verbatim** in their original line order (with line endings normalized to LF and any leading BOM stripped).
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

*Swift references:* `ReminderTSVLine` (`ios/WorkReminders/Shared/ReminderTSV.swift`), `ReminderLine` & `ReminderParser` (`ios/WorkReminders/ReminderCore.swift`), `ReminderLine` (`WorkReminders.swift`).

### 2.1 Column Layout
Fields are separated by a single ASCII horizontal tab (`\t`, `0x09`):

```
id \t due \t title [\t notes [\t meta [\t extra1 [\t extra2 ...]]]]
```

| Index | Name | Required on parse | Description |
|---|---|---|---|
| 0 | `id` | Yes (non-empty) | Stable reminder identifier |
| 1 | `due` | Yes (empty normalized to `"someday"`) | Strict `"yyyy-MM-dd HH:mm"`, `"someday"`, or free text |
| 2 | `title` | Yes (non-empty) | Single-line reminder title |
| 3 | `notesField` | Optional (default `""`) | Single-line encoded markdown notes (`NotesCodec`) |
| 4 | `meta` | Optional (default empty) | Compact JSON metadata (`ReminderMeta`) |
| 5+ | `extraColumns` | Optional (default `[]`) | Preserved verbatim after column 5 on rewrite |

### 2.2 Parsing (`ReminderTSVLine.init?(line:)`)
1. Split `line` by `"\t"` keeping empty subsequences.
2. Reject (return `nil`) unless `fields.count >= 3 && !fields[0].isEmpty && !fields[2].isEmpty`.
3. `id = fields[0]`.
4. `due = fields[1].isEmpty ? "someday" : fields[1]` (an empty due field is read as `"someday"` and rewritten as `"someday"` whenever the line is re-encoded).
5. `title = fields[2]`.
6. `notesField = fields.count >= 4 ? fields[3] : ""`.
7. `meta = fields.count >= 5 ? ReminderMeta.decode(fields[4]) : .empty`.
8. `extraColumns = fields.count >= 6 ? Array(fields[5...]) : []`.
9. Decoded `notes` is `NotesCodec.notes(fromField: notesField)`.

### 2.3 Encoding (`ReminderTSVLine.text`)
Let `metaField = meta.encodedField`:
- If `extraColumns` is **non-empty** → `id\tdue\ttitle\tnotesField\tmetaField\t<extraColumns joined by "\t">` (columns 4 and 5 are always emitted, even if empty, so extra columns stay at their exact column indices).
- Otherwise (`extraColumns` is empty):
  - If `metaField` is empty and `notesField` is empty → `id\tdue\ttitle` (**3 fields**, no trailing tabs).
  - If `metaField` is empty and `notesField` is non-empty → `id\tdue\ttitle\tnotesField` (**4 fields**).
  - If `metaField` is non-empty → `id\tdue\ttitle\tnotesField\tmetaField` (**5 fields**; when `notesField` is empty this produces two adjacent tabs `\t\t` between `title` and `metaField`).

### 2.4 Field Sanitization & Construction (`ReminderLine.make`, `ReminderLine.sanitizeField`)
`ReminderLine.sanitizeField(_ s: String)`:
- Splits `s` on Unicode whitespace and newline characters (`CharacterSet.whitespacesAndNewlines`), drops empty components, and joins the remaining pieces with a single ASCII space (`" "`).
- This removes leading/trailing whitespace and collapses internal tabs, newlines (`\n`, `\r\n`, `\r`), and repeated spaces into single spaces, guaranteeing that `id`, `due`, and `title` never contain raw tabs or newlines.

`ReminderLine.make(id:dueRaw:title:notes:meta:extraColumns:)`:
1. `cleanID = sanitizeField(id)`
2. `cleanDue = sanitizeField(dueRaw)`; if empty, replaced with `"someday"` (`ReminderLine.undatedDue`).
3. `cleanTitle = sanitizeField(title)`
4. `detailsStr = NotesCodec.field(fromNotes: notes)`
5. Strips `completedAt` (`activeMeta.completedAt = nil`) on **every** platform (iOS, macOS, Android, Windows) so `completedAt` never leaks into active `reminders.tsv` lines, while preserving `repeatRule`, `subtasks`, and `unknownFields`.
6. Encodes via `ReminderTSVLine(id: cleanID, due: dueStr, title: cleanTitle, notesField: detailsStr, meta: activeMeta, extraColumns: extraColumns).text`.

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

### 2.6 `due` Syntax, Strict Parsing & Time Zone / DST Semantics
A `due` string has three forms:

1. **Dated form (strict):** Exactly 16 ASCII bytes matching `yyyy-MM-dd HH:mm`:
   - `yyyy`: 4 ASCII digits `0`–`9`, integer value `1...9999` (`0000` is rejected).
   - `'-'` (byte `0x2D`)
   - `MM`: 2 zero-padded ASCII digits, integer value `1...12`.
   - `'-'` (byte `0x2D`)
   - `dd`: 2 zero-padded ASCII digits, integer value `1...daysInGregorianMonth(year, month)` using the proleptic Gregorian leap-year rule (`(year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)`).
   - `' '` (ASCII space `0x20`)
   - `HH`: 2 zero-padded ASCII digits, integer value `0...23` (`24:00` is rejected).
   - `':'` (byte `0x3A`)
   - `mm`: 2 zero-padded ASCII digits, integer value `0...59` (`23:60` is rejected).
   - No leading/trailing whitespace, no seconds, no non-ASCII digits, no unpadded single digits (e.g. `"2026-1-5 9:00"`), and **no date roll-over** (e.g. `"2026-02-30 10:00"`, `"2026-02-29 10:00"`, `"2026-04-31 10:00"` are rejected).
   - Interpreted as **local wall-clock time** in the device's current time zone (`TimeZone.autoupdatingCurrent`) on the **Gregorian** calendar, with seconds implicitly `:00`. No time zone offset or `Z` suffix is stored: a reminder set for `09:00` fires at `09:00` local time wherever the device is.
   - **DST resolution (normative):**
     - **Spring-forward gap (nonexistent local time):** moves forward by the duration of the gap (e.g. `2026-03-29 02:30` in `Europe/Berlin` resolves to `2026-03-29 03:30+02:00`, epoch `1774747800`; `2026-03-08 02:30` in `America/New_York` resolves to `2026-03-08 03:30-04:00`, epoch `1772955000`).
     - **Fall-back overlap (ambiguous local time):** resolves to the **earlier** instant (the pre-transition/DST offset; e.g. `2026-10-25 02:30` in `Europe/Berlin` resolves to `2026-10-25 02:30+02:00` CEST, epoch `1792888200`; `2026-11-01 01:30` in `America/New_York` resolves to `2026-11-01 01:30-04:00` EDT, epoch `1793511000`).
2. **Undated form:** Exact literal `"someday"` (also produced when reading an empty due field `id\t\ttitle`). `dueDate` is `nil`; **never due**.
3. **Free-text form:** Any other non-empty string (including `"next quarter"`, `"2026-02-30 10:00"`, `"2026-1-5 9:00"`, `"0000-bad"`). Kept verbatim on read/write with `dueDate = nil`; **never due**.

**Due check (`Reminder.isDue(at:nowRaw:)`):**
- `true` **if and only if** `dueDate != nil && dueDate <= now`.
- Always `false` for `"someday"`, empty due fields, and all free-text strings.

### 2.7 Legacy v1 Lines
Format v1 lines had 3 or 4 columns (`id\tdue\ttitle[\tdetails]`) with no 5th metadata column, where `details` stored text paragraphs and backtick-wrapped shell commands (`` `cmd` ``) joined by `" ;; "`.

Mapping to v2:
- Every v1 line is already a valid v2 line with `meta = .empty`.
- `NotesCodec.notes(fromField: notesField)` turns `"Intro ;; `open ~/report` ;; More"` into `"Intro\n`open ~/report`\nMore"`.
- `MDParser.parse(notes)` recognizes each standalone `` `...` `` line as a `.command` block (see [§11.2.7](#1127-legacy-command-line)), and `MDParser.codeCommands` extracts it identically to v1.
- `MDParser` is the **only** canonical parser for notes. The legacy Swift helper `parseDetails` is retained internally only for old Swift tests and is **not** part of the shared format; other implementations must not implement it.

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
- **Literal `" ;; "` inside user notes:** Not escaped (known limitation; see [§13](#13-known-limitations)).

---

## 4. Meta JSON (`ReminderMeta`)

*Swift references:* `ReminderMeta`, `MetaJSONValue`, `WireMetaEncode`, `WireMetaDecode`, `LenientDecode`, `RepeatRule`, `Subtask` (`ios/WorkReminders/Shared/ReminderMeta.swift`).

### 4.1 Schema & Keys
A `ReminderMeta` JSON object has three known optional keys plus any preserved unknown top-level keys:

| Key | JSON type | Presence on encode | Description |
|---|---|---|---|
| `"completedAt"` | `string` | Omitted when `nil` or `""` | Completion wall-clock timestamp `"yyyy-MM-dd HH:mm"` (only used in `completed.tsv`) |
| `"repeat"` | `object` | Omitted when `nil` | `{"every":<int >= 1>,"unit":"<unit>"[,"weekend":[...]]}` |
| `"subtasks"` | `array` | Omitted when empty `[]` | Array of `{"done":<bool>,"id":"<string>","title":"<string>"}` |
| *(unknown top-level keys)* | any JSON value | Preserved & re-emitted | Forward-compatibility keys from newer app versions |

### 4.2 Omitted-When-Empty Rules
- **`encodedField`:** Returns `""` (empty string, NOT `"{}"`) when `repeatRule == nil && subtasks.isEmpty && (completedAt == nil || completedAt == "") && unknownFields.isEmpty`.
- **`isEmpty` property:** Returns `repeatRule == nil && subtasks.isEmpty`. Intentionally ignores `completedAt` and `unknownFields` so active-reminder UI checks test only known active metadata, while `encodedField` still serializes `completedAt` and `unknownFields`.

### 4.3 Exact Byte Format as Written
Written using UTF-8 compact JSON equivalent to Swift `JSONEncoder` with `outputFormatting = [.sortedKeys, .withoutEscapingSlashes]`:
- **No insignificant whitespace:** No spaces after `:` or `,`, no newlines.
- **Sorted keys** (lexicographical / Unicode code-point ascending) at **every** object level, including merged unknown top-level keys and any nested objects inside unknown values:
  - Known top-level keys: `"completedAt"`, `"repeat"`, `"subtasks"` (interleaved alphabetically with any unknown top-level keys).
  - `"repeat"` object: `"every"`, `"unit"`, and (only when `unit == "weekday"` and `weekend != [6, 7]`) `"weekend"`.
  - Each subtask object: `"done"`, `"id"`, `"title"`.
- **Forward slash `/`:** **Not** escaped (`/` is written as `/`, NOT `\/`).
- **String escaping:**
  - `"` → `\"`, `\` → `\\`
  - Control characters: `\b` (`U+0008`), `\f` (`U+000C`), `\n` (`U+000A`), `\r` (`U+000D`), `\t` (`U+0009`), and all other `U+0000`–`U+001F` as lowercase `\u00xx` (e.g. `\u0001`).
  - Raw tabs (`0x09`) and newlines (`0x0A`, `0x0D`) are therefore always escaped (`\t`, `\n`, `\r`) and never break the TSV line.
  - Non-ASCII Unicode characters (emoji, Persian/RTL, en-dash, etc.) are emitted as raw UTF-8 bytes, **not** `\uXXXX` escapes.
- **Numbers:** Base-10 integer literals with no decimal point or exponent for integers (e.g. `1`, `2`).
- **Booleans:** `true` or `false`.
- **`completedAt`:** Plain JSON string formatted `"yyyy-MM-dd HH:mm"`.

Example with all three known fields:
```json
{"completedAt":"2026-12-28 14:05","repeat":{"every":1,"unit":"week"},"subtasks":[{"done":false,"id":"k3j9x2","title":"Buy milk / bread"}]}
```

Example with custom weekday weekend and an unknown future key:
```json
{"futureFlag":true,"repeat":{"every":1,"unit":"weekday","weekend":[5]}}
```

### 4.4 Decoding, Malformed Input & Unknown Keys (`ReminderMeta.decode`)
- **Empty string `""`:** Returns `.empty`.
- **Malformed JSON or non-object top-level JSON** (e.g. `"not json"`, `"{broken"`, `"[1,2,3]"`, `"null"`, `"123"`): Returns `.empty` (never throws or fails the line).
- **Per-field lenient decoding (`WireMetaDecode` + `LenientDecode`):** Each top-level key is decoded independently; an invalid value for one key does **not** discard valid sibling keys:
  - `"completedAt"`: non-string or `""` → `nil`.
  - `"repeat"`: non-object, missing `"unit"` or `"every"`, unknown `"unit"`, non-integer `"every"`, or `"every" < 1` → `nil`. If `"unit" == "weekday"` and `"every" >= 1`, `every` is normalized to `1`. See [§5.2](#52-weekday-weekend-field) for `"weekend"` validation.
  - `"subtasks"`: if not an array → `[]`. If an array, each element is decoded leniently: malformed elements (missing `"id"`, `"title"`, or `"done"`, or wrong types) are skipped; decoded elements with `id.isEmpty || title.isEmpty` are filtered out; remaining elements keep their original array order.
- **Unknown top-level keys (normative preservation):** Every unknown top-level key and its JSON value (null, boolean, number, string, array, or object) **must** be retained on read and re-emitted on encode in sorted key order — including across composer edits, subtask toggles, repeat advancement, completion logging, and restore.
- **Unknown nested keys:** Unknown keys nested *inside* `"repeat"` or *inside* individual subtask objects are ignored on read and may be dropped on rewrite (see [§13](#13-known-limitations)).

---

## 5. Repeat Rules (`RepeatRule`)

*Swift references:* `RepeatRule`, `WeekendDays` (`ios/WorkReminders/Shared/ReminderMeta.swift`).

### 5.1 Units & `every`
Valid `unit` strings: `"day"`, `"week"`, `"month"`, `"year"`, `"weekday"`.
- In programmatic construction (`RepeatRule(unit:every:weekend:)`): `every` is `1` when `unit == .weekday`, else `max(1, every)`.
- On JSON decode: `every` must be an integer `>= 1` (otherwise the `"repeat"` field is discarded as invalid); for `unit == .weekday`, any `every >= 1` is normalized to `1`.

### 5.2 Weekday `"weekend"` Field
For `unit == "weekday"`, the `"repeat"` object accepts an optional `"weekend"` key specifying which days are skipped:
- **Type & encoding:** JSON array of ISO 8601 weekday integers (`1` = Monday, `2` = Tuesday, `3` = Wednesday, `4` = Thursday, `5` = Friday, `6` = Saturday, `7` = Sunday).
- **Validity rules (strict on read):**
  - Must be an array of integers (not strings, booleans, floats, or null).
  - Length must be at least `1` and at most `6` (you cannot skip 0 days or all 7 days).
  - Every element must be in `1...7`.
  - Elements must be **strictly ascending** (ascending order with no duplicates: `a[i] < a[i+1]`).
- **Default & omission rule:** A missing `"weekend"` key means **`[6, 7]`** (Saturday & Sunday). On encode, `"weekend"` **must be omitted** whenever the effective weekend equals `[6, 7]`, keeping all existing v2 lines byte-identical.
- **Invalid `"weekend"` on read:** Treated as missing (defaults to `[6, 7]`) without discarding the rest of the `"repeat"` rule.
- **Non-weekday units:** `"weekend"` on `"day"`, `"week"`, `"month"`, or `"year"` is ignored on read and **never** written.
- **Per-device default setting (UI convention, not stored in TSV):** Each device stores a local Weekend setting (defaulting on first launch to the device region's weekend, e.g. `[5]` for `fa_IR`, `[5, 6]` for `ar_SA`, `[6, 7]` for `en_US`), applied to newly created Weekdays reminders. Editing an existing reminder preserves its stored `"weekend"` unless the user re-picks Weekdays.

Examples:
- `{"every":1,"unit":"weekday"}` → skips Saturday & Sunday (`[6, 7]`).
- `{"every":1,"unit":"weekday","weekend":[5]}` → skips Friday (`[5]`).
- `{"every":1,"unit":"weekday","weekend":[5,6]}` → skips Friday & Saturday (`[5, 6]`).
- `{"every":1,"unit":"weekday","weekend":[7]}` → skips Sunday (`[7]`).

### 5.3 `shortLabel` Strings

| `unit` | `every` | `shortLabel` |
|---|---|---|
| `weekday` | any (any `weekend`) | `"Weekdays"` |
| `day` | `1` | `"Daily"` |
| `day` | `n > 1` | `"Every <n> days"` |
| `week` | `1` | `"Weekly"` |
| `week` | `n > 1` | `"Every <n> weeks"` |
| `month` | `1` | `"Monthly"` |
| `month` | `n > 1` | `"Every <n> months"` |
| `year` | `1` | `"Yearly"` |
| `year` | `n > 1` | `"Every <n> years"` |

### 5.4 `nextDue(after due: Date, now: Date, calendar: Calendar) -> Date`
- **Calendar & Time Zone (normative):** Always uses the **Gregorian** calendar in the target/device time zone (`TimeZone.autoupdatingCurrent` by default, or the supplied `calendar.timeZone`). Never depends on `Calendar.current`'s calendar identifier (e.g. Persian/Japanese) or locale weekend definition.
- **Anchor:** Always advances from the **original `due`** (never incrementally from intermediate clamped dates), so month-end, leap-day, and DST-gap schedules never drift.
- **Strict inequality:** Returns the first occurrence **strictly after `now`** (`candidate > now`, **not** `>=`).
- **Minimum step:** `k` (or `step`) starts at `1`, so even when `due > now` (completing a future reminder early), it always advances by at least one interval past `due`.
- **Loop bound:** `maxSteps = 100_000`.

#### 5.4.1 `weekday` Mode
Let `weekendSet` be the rule's `effectiveWeekend` (its `"weekend"` array if present and valid, else `{6, 7}`). For any Gregorian date, compute its ISO weekday (`1` = Monday … `7` = Sunday):
1. For `step` in `1...100_000`:
   - `candidate = greg.date(byAdding: .day, value: step, to: due)` (preserving wall-clock hour and minute).
   - If `candidate > now` and `!weekendSet.contains(isoWeekday(candidate))`, return `candidate`.
2. Fallback (if `due` is >100,000 days in the past): for `step` in `1...14`, return the first `greg.date(byAdding: .day, value: step, to: now)` whose ISO weekday is not in `weekendSet`; else `now + 86_400` seconds.

#### 5.4.2 `day`, `week`, `month`, `year` Modes
Map `(unit, every)` to `(component, multiplier)`:
- `day` → `(.day, every)`
- `week` → `(.day, every * 7)`
- `month` → `(.month, every)`
- `year` → `(.year, every)`

1. For `k` in `1...100_000`:
   - `delta = k * multiplier` (stop if integer overflow).
   - `candidate = greg.date(byAdding: component, value: delta, to: due)`.
   - If `candidate > now`, return `candidate`.
2. Fallback: `greg.date(byAdding: component, value: multiplier, to: now) ?? (now + 86_400)`.

#### 5.4.3 Calendar & DST Edge Cases
- **Month-end clamping (no drift):** Adding `k * every` months to `due` clamps the day-of-month to the last valid day of the target month while keeping the original `due` as anchor:
  - `2027-01-31 09:00` + 1 month → `2027-02-28 09:00`
  - `2027-01-31 09:00` + 2 months (when `now` is in March) → `2027-03-31 09:00`
  - `2028-01-31 09:00` + 1 month (leap year) → `2028-02-29 09:00`
- **Leap-day yearly (no drift):**
  - `2028-02-29 09:00` + 1 year → `2029-02-28 09:00`
  - `2028-02-29 09:00` + 4 years (when `now` is in 2031) → `2032-02-29 09:00`
- **DST transitions (normative):**
  - Adding calendar days/months/years preserves the **local wall-clock time** (`HH:mm`), so a `09:00` daily reminder stays at `09:00` across a 23-hour spring-forward day and a 25-hour fall-back day.
  - **Spring-forward gap:** If the resulting local wall-clock time does not exist, it moves forward by the gap duration for that occurrence only, while subsequent occurrences still anchor to `due`'s original wall-clock time:
    - `2026-03-28 02:30` daily (`Europe/Berlin`): `k = 1` → `2026-03-29 03:30` (`+02:00`, epoch `1774747800`); `k = 2` → `2026-03-30 02:30` (`+02:00`, epoch `1774830600`).
  - **Fall-back overlap:** If the resulting local wall-clock time is ambiguous, it resolves to the **earlier** instant:
    - `2026-10-24 02:30` daily (`Europe/Berlin`): `k = 1` → `2026-10-25 02:30` (`+02:00` CEST, epoch `1792888200`); `k = 2` → `2026-10-26 02:30` (`+01:00` CET, epoch `1792978200`).

---

## 6. Mark Done Semantics

*Swift references:* `ReminderTSVLine.advancedForCompletion` (`ios/WorkReminders/Shared/ReminderTSV.swift`), `CompletedLog.entry` (`ios/WorkReminders/Shared/CompletedLog.swift`), `ReminderFileStore.completeKeepingSync` (`ios/WorkReminders/ReminderFileStore.swift`), `ReminderStore.completeKeeping` (`WorkReminders.swift`).

Let `target` be the fresh `ReminderTSVLine` read from `reminders.tsv` for `id`, and `now` be the completion timestamp.

### 6.1 Repeating vs Non-Repeating
A reminder advances on completion **if and only if** `target.meta.repeatRule != nil` **and** `ReminderTSVLine.parseDue(target.due) != nil`. (A repeating reminder whose `due` is `"someday"` or free text cannot advance and is treated as non-repeating.)

- **Non-repeating (or repeating without a parseable due date):**
  - Active `reminders.tsv`: the line is **removed** (`removeReminder`).
- **Repeating with a parseable due date (`advancedForCompletion(now:calendar:)`):**
  - Active `reminders.tsv`: the line is **replaced in place** (keeping its line index in the file) with:
    - `id`, `title`, `notesField`, `extraColumns`: unchanged.
    - `due`: `formatDue(rule.nextDue(after: currentDue, now: now, calendar: calendar), timeZone: calendar.timeZone)`.
    - `meta.repeatRule`: unchanged (including any custom `"weekend"`).
    - `meta.subtasks`: same order, `id`, and `title`, with every subtask's `done` reset to `false`.
    - `meta.completedAt`: `nil`.
    - `meta.unknownFields`: preserved unchanged.

### 6.2 When "Keep Completed" Is Enabled
1. Build a snapshot of the **pre-advance** `target` via `CompletedLog.entry(for: target, completedAt: now)`:
   - Keeps `id`, original (old) `due`, `title`, `notesField`, `subtasks` (with their exact `done` states at completion time), `meta.unknownFields`, and `extraColumns`.
   - Drops `repeatRule` (`nil`).
   - Sets `completedAt = formatDue(now)`.
2. **Write order:** Append the snapshot to `completed.tsv` **first**, then update (advance) or remove the line in `reminders.tsv` **second**. If the second write fails or the reminder disappeared concurrently, perform a best-effort removal of the appended line from `completed.tsv`.
3. Clear `notified` entries for `id` (Mac only).

---

## 7. Subtasks

*Swift references:* `Subtask` (`ios/WorkReminders/Shared/ReminderMeta.swift`), `ReminderTSVLine.togglingSubtask` & `settingSubtask` (`ios/WorkReminders/Shared/ReminderTSV.swift`).

- **Structure:** Flat, **one level only** (no nested subtasks). Stored in order inside `meta.subtasks`. Each subtask has:
  - `id: String` (non-empty)
  - `title: String` (non-empty; sanitized via `ReminderLine.sanitizeField` when edited in the composer)
  - `done: Bool` (default `false`)
- **ID generation (`Subtask.makeID(existing:)`):** 6 characters uniformly chosen from lowercase ASCII alphanumeric `a-z0-9`, retrying until not in `existing`.
- **Toggle (`togglingSubtask(id:)`):** Finds the first subtask with `subtask.id == id`, flips `done = !done`, and returns the updated `ReminderTSVLine` (preserving all other fields, subtask order, notes, repeat rule, unknown top-level meta keys, and extra TSV columns). Returns `nil` if `id` is not found.
- **Set (`settingSubtask(id:done:)`):** Finds the first subtask with `subtask.id == id`, sets `subtask.done = done` (idempotent when already equal), and returns the updated `ReminderTSVLine`. Returns `nil` if `id` is not found.
- **Ordering:** Subtasks preserve their exact array order in JSON; apps never re-sort subtasks on toggle or save.

---

## 8. Completed Log (`CompletedLog`)

*Swift references:* `CompletedLog`, `CompletedEntry` (`ios/WorkReminders/Shared/CompletedLog.swift`).

### 8.1 Entry Format (`CompletedLog.entry(for:completedAt:)`)
Uses the exact same TSV v2 line format as `reminders.tsv`, with `meta.completedAt` set to `formatDue(completedAt)` (`"yyyy-MM-dd HH:mm"`), `meta.repeatRule = nil`, and `meta.subtasks`, `meta.unknownFields`, and `extraColumns` copied verbatim. Because `completedAt` is non-empty, a completed line always has at least 5 tab-separated fields (with an empty 4th field `\t\t` if `notesField` is empty).

### 8.2 Appending (`CompletedLog.appending(_ entryLine:to text:)`)
Splits `text` via `CompletedLog.splitLines` (stripping any leading BOM and normalizing `\r\n`/`\r`/`\n`), appends `entryLine` at the end, and returns `lines.joined(separator: "\n") + "\n"`.

### 8.3 Removing (`CompletedLog.removing(exactLine:from text:)`)
Splits `text` via `CompletedLog.splitLines` and searches for the **first** line equal to `exactLine`:
- If not found: returns `(text: text, removed: false)` with `text` returned unchanged.
- If found: removes only that first occurrence and returns `(text: lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n", removed: true)`.

### 8.4 Listing & Ordering (`CompletedLog.entries(in text:)`)
1. Splits `text` via `CompletedLog.splitLines`, keeping each line's 0-based `index`.
2. Skips lines where `ReminderTSVLine(line:)` returns `nil`.
3. Parses `completedAt = tsv.meta.completedAt.flatMap(ReminderTSVLine.parseDue)` (strict parsing).
4. Sorts entries:
   - Parseable `completedAt` comes **before** `nil` `completedAt`.
   - When both have parseable `completedAt`: newer timestamp first (`l > r`); ties broken by **later file index first** (`lhs.index > rhs.index`, i.e., more recently appended first).
   - When both have `nil` `completedAt`: later file index first (`lhs.index > rhs.index`).

### 8.5 Restoring (`CompletedLog.restoredLine(from entry:existingIDs:)`)
Builds an active `reminders.tsv` line from a completed `ReminderTSVLine`:
- **ID collision rule:** If `!entry.id.isEmpty && !existingIDs.contains(entry.id)`, reuse `entry.id`. Otherwise (e.g. a repeating reminder still occupies that `id` in `reminders.tsv`), generate a new ID with `ReminderLine.makeID(title: entry.title, existingIDs: existingIDs)`.
- Strips `completedAt` (`restoredMeta.completedAt = nil`).
- Preserves `due`, `title`, `notesField`, `meta.subtasks`, `meta.repeatRule` (which is `nil` for standard completed snapshots), `meta.unknownFields`, and `extraColumns`.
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
1. Start `resultLines = ReminderParser.splitLines(folder)` (every line from `folder` is kept verbatim in its original order, including blank or non-standard lines, with any leading BOM stripped and line endings normalized to LF).
2. Seed two sets from `folder`:
   - `existingIDs`: `firstField(of: line)` for every line in `folder` where `firstField` is non-empty (even if the line is otherwise malformed).
   - `existingContents`: for every valid `ReminderTSVLine(line:)` in `folder`, add content key `(due: tsv.due, title: tsv.title, details: tsv.notesField, meta: tsv.meta.encodedField, extraColumns: tsv.extraColumns)`. Note that `due` normalizes empty to `"someday"`, `meta` is canonicalized JSON (including unknown top-level keys), and 3-field vs empty-4th-field lines both have `details == ""`.
3. Iterate `line` in `ReminderParser.splitLines(device)`:
   - If `ReminderTSVLine(line: line)` is `nil`, skip it (invalid/blank device lines are dropped).
   - Compute `contentKey = (tsv.due, tsv.title, tsv.notesField, tsv.meta.encodedField, tsv.extraColumns)`.
   - If `existingIDs.contains(tsv.id)` **or** `existingContents.contains(contentKey)`, skip it (**folder wins** on ID conflict; identical content under another ID is deduplicated).
   - Otherwise, append raw `line` verbatim to `resultLines`, insert `tsv.id` into `existingIDs`, insert `contentKey` into `existingContents` (preventing duplicates within `device` too), and increment `addedFromDevice`.
4. Return `text = resultLines.isEmpty ? "" : resultLines.joined(separator: "\n") + "\n"` and `addedFromDevice`.

### 9.2 `sameReminders(_ a: String, _ b: String) -> Bool`
Computes the set of canonical tuples `(id, due, title, details: notesField, meta: meta.encodedField, extraColumns)` across all valid `ReminderTSVLine`s in `a` and `b`, and checks set equality. Ignores line order, leading BOM, CR/CRLF vs LF, invalid/blank lines, duplicate identical lines, trailing empty 4th tabs, and non-canonical JSON key ordering/spacing in `meta`.

### 9.3 File Edit Helpers
All operate on `ReminderParser.splitLines(text)` matching by `firstField(of: line) == id`:
- `removeReminder(id:from:)`: removes the first line whose first tab-field equals `id`; returns `(text, removedLine, index)` or `nil` if absent. Empty result returns `""`.
- `reinsert(line:at:into:)`: if `firstField(of: line)` is non-empty and already present in `text`, returns `text` unchanged; otherwise inserts `line` at `min(max(0, index), lines.count)` and joins with `"\n" + "\n"`.
- `appendReminder(line:to:)`: appends `line` to `splitLines(text)` and returns `lines.joined(separator: "\n") + "\n"`.
- `replaceReminder(id:with:in:)`: replaces the first line matching `id` in place; returns `nil` if absent.
- `mutateReminderLine(id:in:transform:)`: parses the first line matching `id` as `ReminderTSVLine`, passes it to `transform`, and replaces it in place with `updated.text`; returns `(text, oldLine, newLine)` or `nil`.

---

## 10. `notified` File (Mac-only)

*Swift references:* `NotifiedEntries`, `ReminderStore.parseNotified`, `appendNotified`, `clearNotified`, `mutate`, `update`, `delete`, `completeKeeping` (`WorkReminders.swift`).

> **Platform scope (normative):** `notified` in the shared folder is **Mac-only** state. Other platforms (iOS, Android, Windows) **must neither read nor write** the shared `notified` file; they keep their own per-device notified/scheduled alert state locally (for example, OS notification/alarm schedulers or a local app-private ledger).

### 10.1 Format
Plain UTF-8 LF-delimited text file (no BOM on write; leading `U+FEFF` stripped and `\r\n`/`\r`/`\n` split on read via `ReminderTSVLine.splitLines`) where each non-empty line is either:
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

`MDParser` is the **sole canonical** notes parser across all implementations. (Legacy `parseDetails` is not part of the shared format.) `MDParser` is a **block-only** parser: inline markdown (`**bold**`, `_italic_`, `` `code` ``, `[text](url)`, bare `http(s)://` auto-linking) is **not** parsed by `MDParser` — block text strings are kept raw and styled at UI render time (`MDInlineFormatter` using `AttributedString(markdown:options:)` with `.inlineOnlyPreservingWhitespace` plus bare HTTP(S) URL detection).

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
- **Body rows (normative stop condition):** Subsequent lines continue the table while `!isBlank(line) && line.contains("|")` and NOT (`parseFenceOpen`, `parseHeading`, `isHorizontalRule`, `isQuoteLine`). Note that list markers, legacy commands, or image lines containing `|` are **not** excluded and are consumed as table rows if they immediately follow a table without a blank line (e.g. `"- x | y"`). Each row's cell array is padded with `""` if shorter than `headers.count` or truncated if longer. A table may have `0` body rows.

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
  - Computes `indent = leadingIndent(line)` with **no `<= 3` cap** (normative: e.g. `"    - item"` at top level starts a list with `baseIndent = 4`) and `rest = stripIndent(line, columns: indent)`.
  - **Unordered:** starts with `-`, `*`, or `+`, followed by `" "` or `"\t"`.
  - **Ordered:** starts with 1 to 9 ASCII digits (`0`–`9`), followed by `.` or `)`, followed by `" "` or `"\t"`.
  - `content`: remainder after marker + single space/tab, trimmed of `.whitespaces`.
  - **Task prefix (`extractTaskPrefix`):** applies to both unordered and ordered items. If `content` starts with `"[ ]"`, `"[x]"`, or `"[X]"` and either ends right after `"]"` (`text = ""`) or is followed by `" "` or `"\t"` (`text` = remainder trimmed of `.whitespaces`), sets `isTask = true`, `isChecked = (mark != " ")`.
- **Grouping & Nesting (`parseList`):**
  - `baseIndent = firstMarker.indent`, `ordered = firstMarker.isOrdered`, `start = firstMarker.startNumber` (if ordered).
  - Sibling items continue the list when `marker.isOrdered == ordered` and `baseIndent <= marker.indent < baseIndent + 2`. Different unordered markers (`-`/`*`/`+`) or ordered delimiters (`.`/`)`) stay in the same list.
  - **Blank lines between items (normative):** Any number of consecutive blank lines (`1+`) between items are skipped if the next non-blank line is a compatible sibling marker (so `"- a\n\n\n- b"` produces a **single** list with 2 items).
  - **Child lines:** Lines after an item with `leadingIndent >= baseIndent + 2` (plus any number of intermediate blank lines if followed by a line with `leadingIndent >= baseIndent + 2`) are collected, dedented by the minimum `leadingIndent` among non-blank child lines, and recursively parsed via `parseBlocks`.
  - Non-blank lines indented `< baseIndent + 2` that are not compatible sibling markers end the list (no lazy paragraph continuation).

#### 11.2.7 Legacy Command Line
- Trim leading/trailing whitespace (`CharacterSet.whitespaces`).
- Must have `count >= 3`, start with `` ` ``, end with `` ` ``, and the inner substring (kept untrimmed!) must be non-empty and contain no `` ` ``.

#### 11.2.8 Standalone Image Line
- Trim leading/trailing whitespace (`CharacterSet.whitespaces`).
- Must start with `"!["` and end with `")"`.
- Split the inner body on the **first** `"]("` into `alt` and `urlString` (with `urlString` trimmed of `.whitespaces`).
- Reject if `alt` contains `"]"`, `urlString` contains `")"`, or `urlString` is empty.
- **Explicit URL validation (normative — do not rely on platform `URL`/`URI` leniency):**
  1. `urlString` must contain **no** whitespace (`UnicodeScalar.properties.isWhitespace`) and no ASCII control characters (`U+0000`–`U+001F`, `U+007F`).
  2. `urlString` must start with `"http://"` or `"https://"` (ASCII case-insensitive on the scheme).
  3. Extract the authority component between `"://"` and the first `"/"`, `"?"`, `"#"`, or end-of-string; strip any optional `"userinfo@"` prefix up to the last `"@"`.
  4. The host portion of the authority must be **non-empty**:
     - If starting with `"["`, must have a matching `"]"` with non-empty content inside, optionally followed by `":"` and ASCII digits.
     - Otherwise, if containing `":"`, the part before `":"` must be non-empty and the port after `":"` must be ASCII digits (or empty).
  5. Non-ASCII characters in the path/query/host (e.g. `https://example.com/تست.png`) are allowed as long as rules 1–4 hold.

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

To allow older v2 apps to coexist safely with newer format versions (such as planned v3):
1. **Untouched lines are never rewritten:** Targeted edits (`removeReminder`, `replaceReminder`, `mutateReminderLine`, `appendReminder`) only modify the target line and write every other line back verbatim.
2. **Extra TSV columns (column 6+) are preserved:** `ReminderTSVLine(line:)` retains all columns after column 5 and re-emits them verbatim after the `meta` column whenever the line is rewritten (edits, subtask toggles, repeat advancement, completion logging, restore).
3. **Unknown top-level JSON keys in `meta` are preserved:** `ReminderMeta.decode` retains all unknown top-level keys (any JSON value) and re-emits them on encode merged into the sorted key order across all rewrite paths.
4. **Unknown values inside known `meta` keys degrade leniently:** `LenientDecode` ensures an unknown `repeat.unit`, invalid `repeat.weekend`, or malformed subtask element only discards that field/element instead of discarding the entire `meta` object or the reminder line.

---

## 13. Known Limitations

1. **Literal `" ;; "` inside user notes:** The notes line separator `" ;; "` is not escaped in format v2. If a user types literal `" ;; "` inside a note line (e.g. `"Wait ;; what"`), `NotesCodec.field(fromNotes:)` writes it as `"Wait ;; what"`, and `NotesCodec.notes(fromField:)` decodes it back as two lines (`"Wait\nwhat"`).
2. **Unknown keys nested inside `"repeat"` or subtask objects:** While unknown **top-level** keys in `meta` and extra TSV columns beyond column 5 are preserved round-trip, unknown keys nested inside `"repeat"` or inside individual subtask objects may still be dropped when a line is rewritten.
