# Spike (d): font subsetting

**Question:** how small do the 20 bundled TTFs get when subset to the scripts
Office documents realistically use? **Threshold:** at most 1.5 MB compressed.

**Result: GO. 7.08 MB raw / 3.52 MB gzip becomes 1.88 MB raw / 1.06 MB gzip
(-73% raw, -70% compressed), under the 1.5 MB limit with 0.44 MB headroom.**

Method (`subset.py`, fontTools 4.60.2, outputs to a scratch dir only):
Unicode set of 1,804 code points: Basic Latin, Latin-1 Supplement, Latin
Extended-A and -B, Greek and Coptic, Cyrillic, General Punctuation, Currency
Symbols, Letterlike Symbols, Arrows, Mathematical Operators, Box Drawing and
Blocks, Geometric Shapes, fi/fl ligatures, plus a few check marks and bullets.
Hinting dropped (`fpgm`, `prep`, `cvt `, glyph instructions, `gasp`, `DSIG`).
Layout features kept: `kern liga clig ccmp locl mark mkmk`. Name table cut to
licence and family IDs. Sizes: raw TTF and `gzip -9` (close to the deflate
that APK/IPA assets get; WOFF2 is not usable because Flutter's `FontLoader`
needs TTF/OTF).

| Family (4 styles each) | raw before | gzip before | raw after | gzip after |
|---|---:|---:|---:|---:|
| Carlito | 2,734,244 | 1,150,388 | 694,840 | 344,351 |
| Caladea | 333,228 | 166,762 | 172,636 | 93,945 |
| Liberation Sans | 1,649,980 | 853,440 | 372,232 | 228,964 |
| Liberation Serif | 1,516,076 | 834,027 | 400,608 | 236,372 |
| Liberation Mono | 1,193,108 | 683,542 | 331,788 | 212,547 |
| **Total (20 fonts)** | **7,426,636** | **3,688,159** | **1,972,104** | **1,116,179** |

(Totals in bytes: 1,116,179 gzip after = 1.06 MiB = 1.12 MB decimal. Either way it
is under 1.5 MB. "MB" in the headline is MiB, matching the roadmap's 7.1 MB /
3.5 MB baseline.)

Coverage: 0 requested code points were lost from any font that had them.
Caladea (Cambria substitute) only covers 388 of the 1,804 requested code
points because it has no Greek or Cyrillic; Carlito covers 1,034 and the
Liberation families about 1,085 to 1,099. Text outside the subset (CJK, Arabic,
Hebrew, Thai, Devanagari, emoji) was never covered by these fonts and falls
back to the platform font, as today.

Notes for P3: glyph counts only drop to about 1,125 to 1,185 per font (from
2,420 to 2,785; Caladea 424 from 464) because GSUB closure keeps alternates.
Subsetting drops hinting; check text rendering on a device at 8 to 10 pt before
shipping (not measured here). `report.txt` is the full per-font output.
