# Fidelity fixtures

Inputs of the fidelity scoreboard (`tool/fidelity/corpus.yaml`, `docs/fidelity.md`).
No internet downloads; nothing here is third-party content.

| File | Source |
|---|---|
| `typography.html`, `rtl.html`, `tables.html` | Written for this repository (plain HTML, no external content). |
| `typography.{docx,doc,odt}`, `rtl.{docx,doc,odt}`, `tables.{doc,odt}` | Generated locally with macOS `textutil` (27.0): `textutil -convert <ext> <name>.html -output <name>.<ext>`. textutil drops highlight, small caps, letter spacing and (in DOCX) tables, keeps `w:vertAlign`, `w:strike`, `w:bidi` and `w:jc`. |
