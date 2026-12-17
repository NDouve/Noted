# Flaky-test quarantine

`.github/quarantine.json` lists tests whose failure does not fail CI. It starts
empty (`[]`). `.github/scripts/quarantine.dart` judges each package's
`flutter test` run against it (`ci.yml`, step Test). The test still runs in
full; nothing in a test file is skipped or loosened.

## Behaviour in CI
- A failed test an entry names: `::warning` (entry, owner, `fixByRun`); the job passes.
- Any other failure, or a timeout: the job fails as before.
- A quarantined test that passes: `::notice`, so the entry can be removed.
- An expired, malformed or forbidden entry: `::error`; the job fails.

## Entry
```json
{
  "file": "app/test/some_test.dart",
  "test": "group name test name (or a unique prefix)",
  "package": "app",
  "owner": "pm",
  "addedRun": "2026-12-16-01",
  "fixByRun": "2026-12-17-02",
  "expires": "2026-12-20"
}
```
- `file`: repo-relative; `package`: the package directory (`app`, `packages/x`).
- `test`: the full name as `flutter test` prints it (group names included); it matches by prefix.
- `owner`: a build role (`pm`, `builder`, `reviewer`, `reviewer-ui`), never a person.
- `expires`: an ISO date, at most 7 days after the date in `addedRun`. An entry lasts two runs.

## Rules
- The PM adds an entry when a flake is confirmed and a fix is queued, and
  removes or renews it at each finish (a renewal sets a new `expires`, still
  within 7 days of today, and a new `addedRun`).
- Never covered (the check rejects the entry): `delete_sites_test`,
  `stored_reads_test`, `invariant_test`, `version_gate*_test`,
  `recovery_store*_test`, `*codec*_test`, `*_source_test`.

## Tests
`dart .github/scripts/test/quarantine_test.dart` (step "Test the annotation script").
