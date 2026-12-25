# Report fixtures
SPDX-License-Identifier: MPL-2.0


All payloads CC0-1.0. Expected importer outcomes are PROPOSED where module contract is PENDING; no Noted runtime claim.

| File | Expected result / purpose |
|---|---|
| `categories.csv` | 3 categories; total 13; heating largest 8. |
| `categories.json` | Same categorical series; 3 categories, sum 13. |
| `daily.csv` | 3 observations, kWh sum 4.0; time ordering across leap day; temp min/max 18/20. |
| `daily.json` | Same 3 observations as daily.csv; sum 4.0. |
| `missing.csv` | 3 rows, 1 missing, zero distinct from missing; mean of present=2, gap at Feb 29. |
| `missing.json` | 3 objects, 1 null, 0 not missing; mean 2. |
| `one.csv` | 1 point, sum 2; no divide by zero for axes. |
| `one.json` | 1 point, sum 2. |
| `pivot.csv` | 5 observations; zone A=6 B=9; lighting=3 heating=12; grand total 15; filter day 2024-02-29 total 10. |
| `pivot.json` | Same pivot dataset and totals as pivot.csv. |
