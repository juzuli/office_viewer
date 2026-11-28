# OpenDocument fixtures

| File | Source |
|---|---|
| `sample.odt` | Generated locally with macOS `textutil` (27.0): `textutil -convert odt sample_odt.html -output sample.odt`. The HTML source is `sample_odt.html` (written for this repository, no third-party content). |

No internet downloads. `textutil` writes lists as indented paragraphs with a bullet
or number character, headings as styled paragraphs and tables without borders, so the
synthetic packages built in the tests cover what it does not: `text:list` styles,
`text:h` outline levels, master pages with headers, spans and spreadsheets or
presentations. ODS and ODP files are written by the test helper
`test/engines/office/helpers/odf_writer.dart` (XML strings in a zip with a stored
`mimetype` first), because no tool on the build machine writes them; these have not been
opened in LibreOffice, so they prove the readers against the specification, not against
LibreOffice output.

The encryption tests have no fixtures at all: their inputs are produced at run time by
`test/engines/office/helpers/office_encryptors.dart`. Real Office-encrypted files were
not available (see docs/formats-p8.md).
