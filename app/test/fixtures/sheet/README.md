# Sheet import fixtures

SPDX-License-Identifier: CC0-1.0

Public-domain test files (CC0-1.0), made for Noted. What each one must give:

| File | Result |
|---|---|
| `bom.csv` | A UTF-8 byte order mark; 2 data rows; the first field is `id`. |
| `quoted.csv` | 2 data rows, 3 columns; a comma and doubled quotes inside fields. |
| `multiline.csv` | 2 data rows, 2 columns; a line break inside a field. |
| `semicolon.csv` | 2 data rows, 3 columns; semicolons, decimal points. |
| `multi-sheet-1900.xlsx` | Sheets Main, Sheet2, Empty; A1:D1 merged; formulas, two of them with functions Noted doesn't have; dates in the 1900 system. |
| `dates-1904.xlsx` | The 1904 date system: A2:A4 are 1904-01-01, 1904-01-02 and 2024-02-29; B2:B4 are the plain numbers 0, 1 and 43889. |
| `phantom-date-1900.xlsx` | As `multi-sheet-1900.xlsx`, with the serial number 60 (29 February 1900) in D4. |
| `broken-formula.xlsx` | As `multi-sheet-1900.xlsx`, with the unreadable formula `SUM(B3:` in E3. |
