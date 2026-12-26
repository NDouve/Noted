# Plan vectors and fixtures

178 cases for the plan's geometry, run by `plan_vectors_test.dart`.

- `vectors/`: the Plan review of 2026-12-13 (its `plan/vectors` folder): five files of cases, and the three plans they refer to.
- `plans/`: the same three plans as the module review of 2026-12-13 gave them (its `fixtures/plan` folder).
- **Source:** both copied byte for byte. Since then the expected wall end and length of 20 cases (`P-TYPED-*` and `P-ANGLE-*`) were corrected, when coordinates went from steps of 0.000001 m to 0.000000001 m, and 3 cases that disagreed with the rest: in `P-LENGTH-DIR` and `P-BOUND-out` wall a no longer lies along the new wall (`P-REJECT-07` and `P-REJECT-08` refuse that), and `P-HIDDEN` expects the refusal of a hidden layer.
- **Licence:** CC0-1.0.
- **Not edited to fit the model.** All 178 pass, without an exception.

The three plans aren't the box's own data: the test builds each one with the box's commands. Coordinates may differ by 0.000000001 m, a wall's length by twice that, areas and perimeters by 0.00001; labels, status, snap kind and reject reason are exact.
