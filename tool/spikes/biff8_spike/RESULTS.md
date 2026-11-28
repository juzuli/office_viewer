# Spike (e): pure-Dart CFB reader + BIFF8 walker

**Question:** can we read sheet names, the shared-string table and cell values
from a legacy `.xls` with small pure-Dart code (no Office Oxide)?

**Result: GO for the BIFF8 value path.** On
`packages/office_viewer_engine_convert/test/fixtures/sample.xls` (Apache POI
`SampleSS.xls`, 17,408 bytes) the spike reproduces every cell the convert
engine's XLSX output contains.

Run: `cd tool/spikes/biff8_spike && dart pub get && dart run bin/biff8_spike.dart <file.xls> [--compare converted.xlsx]`

What it does (`bin/biff8_spike.dart`, about 480 lines, deps only `archive`/`xml`
for the compare mode): CFB header, DIFAT/FAT, directory, mini stream and
miniFAT; `Workbook` stream; BIFF8 record walker with CONTINUE merging;
`BOUNDSHEET`, `SST` (strings split across CONTINUE records, compressed and
UTF-16 runs, rich-text and phonetic skip), `LABELSST`, `LABEL`, `NUMBER`, `RK`
(all four encodings), `MULRK`.

Output on the fixture:

```
CFB: sector 512 B, streams: Workbook(13760), SummaryInformation(408), DocumentSummaryInformation(280), CompObj(114)
sheets (3): "First Sheet", "Sheet Number 2", "Sheet3"
SST: 11 unique strings read (header: unique 11, total refs 11)
first cells: "First Sheet" R1C1 "Test spreadsheet" / R2C1 "2nd row" / R2C2 "2nd row 2nd column" / R4C1 "This one is red" /
  "Sheet Number 2" R1C1 "Start of 2nd sheet" ... R6C1..R6C4 "cb=1" "cb=10" "cb=2" "cb=sum", R7C1..R7C3 [MULRK] 1.0 10.0 2.0
```

The file has only 14 decodable cells in total (fewer than the 20 requested), so
the "first 20" print shows all of them.

**Match vs the convert engine:** I converted the same file with
`LegacyConverter.convert` (Office Oxide, macOS arm64 dylib, 36 ms) and read the
resulting XLSX's shared strings and cells. **14 of 14 BIFF8 cells match the
XLSX (0 mismatched, 0 missing)**; sheet names also match. The one XLSX cell the
spike does not produce is the `SUM` formula in "Sheet Number 2" (`FORMULA`
record 0x0006 is not decoded by the spike).

Parse time: 22 ms for CFB + BIFF8 on this file including Dart VM JIT warm-up
(a first-run number, not a benchmark).

Limits of this evidence (do not over-read it):

- One tiny fixture, and it holds no dates, number formats, merged cells, styles,
  formulas, booleans/errors, hidden sheets or more than one SST CONTINUE
  boundary in practice. XF/FORMAT parsing (dates, currency), `FORMULA` cached
  values (including string results), `BLANK`/`MULBLANK`, `MERGEDCELLS`, column
  widths, fonts and fills are all still to be written in P6.
- BIFF5/7 (`Book` stream) is out of scope, as in the plan.
- Parity should be checked on a larger corpus against Office Oxide as the dev
  oracle once P6 starts.
