# 0021: Documentation discipline: supersede, revisit, evidence, traceable requirements

Status: accepted · 2026-12-09
Relates to: Autonomy design package conventions

## Decision
- A decision changes through a **new ADR** that supersedes the old one, never by editing the
  decision in place. The old ADR gets only a "Superseded by" line.
- Every ADR has a **"Revisit when"** section with a concrete trigger. CI checks it and the index.
- Claims in design documents carry **evidence tags**: [V] verified by a test or inspection here,
  [R] external research with a source, [D] decision of this design, [A] assumption not yet
  verified, [Q] open question.
- Requirements have **ids** and name the check that proves them (`docs/REQUIREMENTS.md`).

## Revisit when
The documentation checks cost more time than they save.
