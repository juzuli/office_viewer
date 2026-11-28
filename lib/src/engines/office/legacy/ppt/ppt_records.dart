/// Record types of [MS-PPT] the reader uses (the 8-byte record header is the
/// one of OfficeArt, see `OdRecords`).
abstract final class PptType {
  static const document = 0x03E8;
  static const documentAtom = 0x03E9;
  static const endDocument = 0x03EA;
  static const slide = 0x03EE;
  static const slideAtom = 0x03EF;
  static const notes = 0x03F0;
  static const environment = 0x03F2;
  static const slidePersistAtom = 0x03F3;
  static const mainMaster = 0x03F8;
  static const slideShowSlideInfoAtom = 0x0400;
  static const exObjList = 0x0409;
  static const ppDrawingGroup = 0x040B;
  static const ppDrawing = 0x040C;
  static const colorSchemeAtom = 0x07F0;
  static const fontCollection = 0x07D5;
  static const oePlaceholderAtom = 0x0BC3;
  static const outlineTextRefAtom = 0x0F9E;
  static const textHeaderAtom = 0x0F9F;
  static const textCharsAtom = 0x0FA0;
  static const styleTextPropAtom = 0x0FA1;
  static const masterTextPropAtom = 0x0FA2;
  static const txMasterStyleAtom = 0x0FA3;
  static const textRulerAtom = 0x0FA6;
  static const textBytesAtom = 0x0FA8;
  static const textSpecInfoAtom = 0x0FAA;
  static const fontEntityAtom = 0x0FB7;
  static const cString = 0x0FBA;
  static const exHyperlinkAtom = 0x0FD3;
  static const exHyperlink = 0x0FD7;
  static const txInteractiveInfoAtom = 0x0FDF;
  static const slideListWithText = 0x0FF0;
  static const interactiveInfo = 0x0FF2;
  static const interactiveInfoAtom = 0x0FF3;
  static const userEditAtom = 0x0FF5;
  static const currentUserAtom = 0x0FF6;
  static const persistDirectoryAtom = 0x1772;
  static const cryptSession10Container = 0x2F14;
}

/// `TextHeaderAtom.textType` ([MS-PPT] `TextTypeEnum`).
abstract final class PptTextType {
  static const title = 0;
  static const body = 1;
  static const notes = 2;
  static const notUsed = 3;
  static const other = 4;
  static const centerBody = 5;
  static const centerTitle = 6;
  static const halfBody = 7;
  static const quarterBody = 8;
}

/// The PPTX placeholder type for an `OEPlaceholderAtom.placeholderId`
/// ([MS-PPT] `PlaceholderEnum`), or null for "none" / unknown.
String? pptPlaceholderToPptx(int id) => switch (id) {
  0x01 || 0x0D || 0x11 => 'title',
  0x03 || 0x0F => 'ctrTitle',
  0x02 || 0x0E || 0x12 => 'body',
  0x04 || 0x10 => 'subTitle',
  0x05 || 0x0B => 'sldImg',
  0x06 || 0x0C => 'body',
  0x07 => 'dt',
  0x08 => 'sldNum',
  0x09 => 'ftr',
  0x0A => 'hdr',
  0x13 || 0x19 => 'obj',
  0x14 => 'chart',
  0x15 => 'tbl',
  0x16 => 'clipArt',
  0x17 => 'dgm',
  0x18 => 'media',
  0x1A => 'pic',
  _ => null,
};
