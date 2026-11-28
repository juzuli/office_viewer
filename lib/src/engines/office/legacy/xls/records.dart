/// BIFF8 record ids ([MS-XLS] 2.3) and small constant tables used by the XLS
/// reader.
abstract final class BiffId {
  static const int bof = 0x0809;
  static const int eof = 0x000A;
  static const int continue_ = 0x003C;

  // BIFF2-4 BOF ids (only seen in very old files).
  static const int bof2 = 0x0009;
  static const int bof3 = 0x0209;
  static const int bof4 = 0x0409;

  // Workbook globals.
  static const int filePass = 0x002F;
  static const int codePage = 0x0042;
  static const int dateMode = 0x0022;
  static const int boundSheet = 0x0085;
  static const int sst = 0x00FC;
  static const int font = 0x0031;
  static const int format = 0x041E;
  static const int xf = 0x00E0;
  static const int palette = 0x0092;
  static const int style = 0x0293;

  // Worksheet.
  static const int dimensions = 0x0200;
  static const int row = 0x0208;
  static const int colInfo = 0x007D;
  static const int defColWidth = 0x0055;
  static const int defaultRowHeight = 0x0225;
  static const int labelSst = 0x00FD;
  static const int label = 0x0204;
  static const int number = 0x0203;
  static const int rk = 0x027E;
  static const int mulRk = 0x00BD;
  static const int boolErr = 0x0205;
  static const int blank = 0x0201;
  static const int mulBlank = 0x00BE;
  static const int formula = 0x0006;
  static const int string = 0x0207;
  static const int mergeCells = 0x00E5;
  static const int hlink = 0x01B8;
  static const int window2 = 0x023E;
  static const int pane = 0x0041;
  static const int msoDrawing = 0x00EC;
  static const int msoDrawingGroup = 0x00EB;
  static const int obj = 0x005D;
}

/// BIFF cell error codes ([MS-XLS] 2.5.97.2) to their display text.
const Map<int, String> biffErrors = {
  0x00: '#NULL!',
  0x07: '#DIV/0!',
  0x0F: '#VALUE!',
  0x17: '#REF!',
  0x1D: '#NAME?',
  0x24: '#NUM!',
  0x2A: '#N/A',
  0x2B: '#GETTING_DATA',
};

/// The default colour table for palette indexes 8..63 (0xRRGGBB).
const List<int> defaultPalette = [
  0x000000, 0xFFFFFF, 0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0xFF00FF,
  0x00FFFF, // 8..15
  0x800000, 0x008000, 0x000080, 0x808000, 0x800080, 0x008080, 0xC0C0C0,
  0x808080, // 16..23
  0x9999FF, 0x993366, 0xFFFFCC, 0xCCFFFF, 0x660066, 0xFF8080, 0x0066CC,
  0xCCCCFF, // 24..31
  0x000080, 0xFF00FF, 0xFFFF00, 0x00FFFF, 0x800080, 0x800000, 0x008080,
  0x0000FF, // 32..39
  0x00CCFF, 0xCCFFFF, 0xCCFFCC, 0xFFFF99, 0x99CCFF, 0xFF99CC, 0xCC99FF,
  0xFFCC99, // 40..47
  0x3366FF, 0x33CCCC, 0x99CC00, 0xFFCC00, 0xFF9900, 0xFF6600, 0x666699,
  0x969696, // 48..55
  0x003366, 0x339966, 0x003300, 0x333300, 0x993300, 0x993366, 0x333399,
  0x333333, // 56..63
];
