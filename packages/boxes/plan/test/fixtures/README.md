# Plan vectors and fixtures

178 cases for the plan's geometry, run by `plan_vectors_test.dart`.

- `vectors/`: the Plan review of 2026-12-13 (its `plan/vectors` folder): five files of cases, and the three plans they refer to.
- `plans/`: the same three plans as the module review of 2026-12-13 gave them (its `fixtures/plan` folder).
- **Source:** both copied byte for byte.
- **Licence:** CC0-1.0.
- **Never edited.** A vector the model disagrees with stays as it is and is listed in the test's `disputedVectors` with what the model gives.

The three plans aren't the box's own data: the test builds each one with the box's commands. Coordinates may differ by 0.000001 m, lengths, areas and perimeters by 0.00001; labels, status, snap kind and reject reason are exact.
