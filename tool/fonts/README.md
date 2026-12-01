# Bundled fonts (maintainers only)

`build_fonts.py` builds the 20 TrueType files in `assets/fonts/` that the Office
engine registers. It is **not** run by CI or by package users; its output is
committed. Re-run it only to change the subset, the families or the sources.

## Why subset and rename

- **Size.** The upstream files are 7.4 MB raw (3.7 MB deflated). Subset to the
  scripts Office documents really use (Basic Latin, Latin-1, Latin Extended-A/B,
  Greek, Cyrillic, general punctuation, currency, letterlike, arrows, maths, box
  drawing, geometric shapes, fi/fl) and unhinted they are 1.97 MB raw (1.12 MB
  gzip -9). Text outside the subset (CJK, Arabic, Devanagari, emoji) was never
  covered by these fonts and falls back to the platform's system fonts.
- **Licence.** The SIL OFL 1.1 lets us modify and redistribute the fonts but a
  *modified* version may not use a **Reserved Font Name**: "Liberation",
  "Arimo", "Tinos", "Cousine" (Liberation) and "Carlito". So every family is
  renamed: `OV Sans`, `OV Serif`, `OV Mono`, `OV Humanist Metric` (Calibri
  metrics; not "... Carlito ...", which is reserved) and `OV Caladea Metric`.
  Copyright and licence name records are kept; the script refuses to write a
  font that still carries a reserved name.

## Running it

```sh
python3 -m venv /tmp/fonts-venv && /tmp/fonts-venv/bin/pip install fonttools
/tmp/fonts-venv/bin/python tool/fonts/build_fonts.py --src /path/to/upstream-ttfs
```

`--src` is a directory with the 20 upstream files, named
`LiberationSans-{Regular,Bold,Italic,BoldItalic}.ttf`, the same for
`LiberationSerif`, `LiberationMono`, `Carlito` and `Caladea`:

- Liberation 2.1.5: https://github.com/liberationfonts/liberation-fonts/releases
- Carlito 1.104: https://github.com/googlefonts/carlito
- Caladea 1.001: https://github.com/huertatipografica/Caladea

The upstream files are not kept in the repository (they were the previous
contents of `assets/fonts/`, see git history before the P3 commit).

The script rewrites `assets/fonts/*.ttf`, copies `tool/fonts/OFL.txt` and
regenerates `assets/fonts/PROVENANCE.md` (source and output SHA-256, sizes,
gzip -9 totals). It prints the total and fails the budget by convention at 1.5
MB compressed; update `docs/size.md` with the new numbers.

## Runtime

`lib/src/engines/office/fonts/font_families.dart` maps Office typeface names to
these families (Arial/Helvetica to sans, Times to serif, Courier to mono,
Calibri to the Humanist metric family, Cambria to Caladea, then name
heuristics). `FontRegistry` registers a family only when a document needs it,
and hosts can add fonts with `FontRegistry.custom(...)`.

If you add a family, extend `BundledFonts` and `build_fonts.py` together.

## Open item

Caladea's upstream licence is to be confirmed (this repository and the files
say OFL 1.1; some mirrors list Apache-2.0). See `THIRD_PARTY_LICENSES.md`.
