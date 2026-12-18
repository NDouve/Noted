# Flaky-test quarantine

`.github/quarantine.json` lists tests whose failure does not fail CI: the
current entries, each with an expiry, and `[]` when none is needed.
`.github/scripts/quarantine.dart` checks the list once before the
packages run, then judges each package's `flutter test` run against it
(`ci.yml`, step Test). The test still runs in full; nothing in a test file is
skipped or loosened.

## Behaviour in CI
- A run is excused only if its exit code is 1, its stream has a `done` event
  with `success: false`, and every failed test is named by an entry. A failed
  test is one with an `error` event or a result other than success. Each is a
  `::warning` (entry, owner, `fixByRun`) and the package passes.
- Anything else fails as before: another failed test, a test that started and
  never finished, fewer tests than the suites announced, an entry whose name
  matches more than one started test, a crash or timeout (any
  other exit code), a cut stream (no `done`, or `success: null` for an engine
  closed early), an error for an unknown test.
- A test the test runner timed out (error text `Test timed out after ...`)
  fails even if an entry names it. A test's own wait that fails
  (`fail('timed out waiting...')`, `pumpAndSettle timed out`, a `.timeout()`
  `TimeoutException after ...: Future not completed`) is an ordinary failure
  and can be quarantined.
- A quarantined test that passes: `::notice`, so the entry can be removed. A
  skipped test is neither.
- An expired, malformed or forbidden entry: `::error`; the job fails.

## Entry
```json
{
  "file": "app/test/some_test.dart",
  "test": "group name test name",
  "package": "app",
  "owner": "pm",
  "addedRun": "2026-12-16-01",
  "fixByRun": "2026-12-17-02",
  "expires": "2026-12-19"
}
```
- `file`: repo-relative; `package`: the package directory (`app`, `packages/x`).
- `test`: the whole test name as `flutter test` prints it (group names
  included). No prefix match. A `(setUpAll)`, `(tearDownAll)` or `loading ...`
  failure can't be named.
- `owner`: a build role (`pm`, `builder`, `reviewer`, `reviewer-ui`), never a person.
- `addedRun`, `fixByRun`: run ids, `YYYY-MM-DD-NN`, each starting with a real
  calendar date; `fixByRun` is later than `addedRun`; `addedRun` is not in the
  future.
- `expires`: an ISO date, not before the date in `addedRun` and at most 3
  days after it. Runs come about daily and CI can't count runs, so the date
  stands for "two runs".

## Rules
- The PM adds an entry when a flake is confirmed and a fix is queued, and
  removes or renews it at each finish (a renewal sets a new `addedRun` and
  `expires`).
- Never covered (the check rejects the entry): `delete_sites_test`,
  `write_sites_test`, `storage_busy_sites_test`, `android_publish_sites_test`,
  `stored_reads_test`, `stored_read_test`, `invariant_test`, `version_gate*_test`,
  `recovery_store*_test`, `*codec*_test`, `disallowed*_test` and
  `page_merge*_test` (the codec guard tests for invariant 2), `*_source_test`.

## Tests
`dart .github/scripts/test/quarantine_test.dart` (step "Test the annotation script").
