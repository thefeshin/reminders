# Work Reminders — Golden Fixtures

Language-neutral, UTF-8 (no BOM, no comments) JSON test fixtures derived from [`docs/FORMAT.md`](../../docs/FORMAT.md). Every implementation (Swift, Kotlin, Blood) runs all files in this directory so all apps read and write byte-identical files.

Every test case object across all files has a unique `name` string within its file.

## Running the Fixtures

- **Swift:** compiled into `coretests` via `ios/Tests/FixtureTests.swift`. Reads fixtures from the directory in the `WR_FIXTURES` environment variable, defaulting to `spec/fixtures` relative to the current working directory.
- **Other languages:** load each `*.json` file below, parse UTF-8 JSON, run every section's cases against your implementation, and fail if any case disagrees with the expected value. For `repeat.json`, pin your calendar/formatter to each case's IANA `timeZone` with the Gregorian calendar and Saturday–Sunday weekends (do not depend on the host machine's time zone or locale).

## File Schemas

### `lines.json`
Tests TSV v2 line parsing/re-encoding (`ReminderTSVLine`), line construction (`ReminderLine.make`), ID generation (`ReminderLine.makeID`), and whole-file parsing/sorting (`ReminderParser.parseReminders`).

- `parseAndEncode[]`:
  - `name` (string)
  - `line` (string): raw single TSV line (without line terminator)
  - `valid` (bool): whether `ReminderTSVLine(line:)` accepts the line
  - When `valid == true`:
    - `expected` (object): `{ id, due, title, notesField, notes, meta }` (`meta` uses the canonical meta object shape below)
    - `expectedReencoded` (string): exact `ReminderTSVLine.text`
    - `expectedLegacyDetails` (optional array of `{ type: "text"|"code", value: string }`): checks `ReminderParser.parseDetails(notesField)` when present
- `makeLine[]`:
  - `name`, `id`, `dueRaw`, `title`, `notes`, `meta`, `expectedLine`
- `makeID[]`:
  - `name`, `title`, `existingIDs` (string[]), `suffixes` (string[], consumed in order as deterministic `randomSuffix`), `expectedID`
- `parseReminders[]`:
  - `name`, `text` (full file text), `expectedIDs` (ordered array of IDs after due-date sorting)

### `notes.json`
Tests `NotesCodec.field(fromNotes:)` and `NotesCodec.notes(fromField:)`.

- `encode[]`: `{ name, notes, expectedField }`
- `decode[]`: `{ name, field, expectedNotes }`

### `meta.json`
Tests `ReminderMeta.encodedField` (exact byte-for-byte JSON) and `ReminderMeta.decode(_:)`.

Canonical meta object shape used across fixtures:
```json
{
  "repeat": { "unit": "day|week|month|year|weekday", "every": 1 } | null,
  "subtasks": [ { "id": "string", "title": "string", "done": false } ],
  "completedAt": "yyyy-MM-dd HH:mm" | null
}
```

- `encode[]`: `{ name, meta, expectedField }`
- `decode[]`: `{ name, field, expectedMeta, expectedReencoded }`

### `repeat.json`
Tests `RepeatRule.nextDue(after:now:calendar:)` and `RepeatRule.shortLabel`.

- `nextDue[]`:
  - `name` (string)
  - `due` (string, `yyyy-MM-dd HH:mm` in `timeZone`)
  - `rule` (`{ unit, every }`)
  - `now` (string, `yyyy-MM-dd HH:mm` in `timeZone`)
  - `timeZone` (IANA time zone identifier, e.g. `"Europe/Berlin"`, `"Asia/Tehran"`, `"UTC"`)
  - `expected` (string, `yyyy-MM-dd HH:mm` in `timeZone`)
- `shortLabel[]`:
  - `name`, `rule` (`{ unit, every }`), `expected` (string)

### `completion.json`
Tests Mark Done semantics (`ReminderTSVLine.advancedForCompletion` + `CompletedLog.entry`).

- `cases[]`:
  - `name` (string)
  - `line` (string): active TSV line before completion
  - `now` (string, `yyyy-MM-dd HH:mm` local wall-clock; chosen away from DST transitions)
  - `expectedActiveLine` (string | null): updated active TSV line if repeating with a parseable due date, or `null` if removed
  - `expectedCompletedLine` (string): exact `completed.tsv` snapshot line

### `subtasks.json`
Tests `ReminderTSVLine.togglingSubtask(id:)` and `ReminderTSVLine.settingSubtask(id:done:)`.

- `toggle[]`: `{ name, line, subtaskID, expectedLine }` (`expectedLine` is `null` if not found)
- `set[]`: `{ name, line, subtaskID, done, expectedLine }` (`expectedLine` is `null` if not found)

### `completed-log.json`
Tests `CompletedLog` operations (`entries`, `appending`, `removing`, `restoredLine`, `merging`).

- `entries[]`: `{ name, text, expectedIDs, expectedLines }`
- `append[]`: `{ name, text, entryLine, expectedText }`
- `remove[]`: `{ name, text, exactLine, expectedText, expectedRemoved }`
- `restore[]`:
  - `name`, `entryLine`, `existingIDs` (string[])
  - `expectNewID` (bool): `false` when `entry.id` is kept verbatim; `true` when collision forces a generated ID
  - When `expectNewID == false`: `expectedLine` (exact TSV line)
  - When `expectNewID == true`: `expectedIDPrefix` (string, e.g. `"standup-"`), `expectedRest` (`"\t<due>\t<title>..."` after the ID)
- `merge[]`: `{ name, folder, device, expectedText }`

### `merge.json`
Tests `mergeReminderTexts(folder:device:)`, `sameReminders(_:_:)`, and file-level edit helpers (`removeReminder`, `reinsert`, `appendReminder`, `replaceReminder`).

- `merge[]`: `{ name, folder, device, expectedText, expectedAddedFromDevice }`
- `sameReminders[]`: `{ name, a, b, expected }`
- `remove[]`: `{ name, text, id, expectedText, expectedRemovedLine, expectedIndex }` (last three `null` when not found)
- `reinsert[]`: `{ name, text, line, index, expectedText }`
- `append[]`: `{ name, text, line, expectedText }`
- `replace[]`: `{ name, text, id, line, expectedText }` (`expectedText` is `null` when not found)

### `notified.json`
Tests `notified` file matching, ownership, appending, and clearing (`NotifiedEntries` & `ReminderStore` in `WorkReminders.swift`).

- `matches[]`: `{ name, fileText, id, due, expected }`
- `belongsTo[]`: `{ name, line, id, expected }`
- `append[]`: `{ name, existingText, id, due, expectedText }`
- `clear[]`: `{ name, existingText, id, expectedText }`

### `markdown.json`
Tests `MDParser.parse(_:)` and `MDParser.codeCommands(in:)`.

- `cases[]`:
  - `name` (string)
  - `input` (string): decoded markdown notes
  - `expectedBlocks` (array of canonical block JSON objects; see `docs/FORMAT.md` §11)
  - `expectedCodeCommands` (string[])
