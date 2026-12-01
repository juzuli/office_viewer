import 'package:xml/xml.dart';

import 'odf_common.dart';

/// One `style:style` (or `style:default-style`): its property groups as plain
/// attribute maps keyed by local name (`font-size`, `margin-left`, ...).
class OdfStyle {
  OdfStyle({
    required this.family,
    required this.name,
    this.parent,
    this.masterPage,
    this.listStyle,
    this.displayName,
    this.defaultOutlineLevel,
  });

  final String family;
  final String name;
  final String? parent;

  /// `style:master-page-name`: a paragraph (or table) with this starts a page
  /// that uses that master page.
  final String? masterPage;

  /// `style:list-style-name` of a paragraph style.
  final String? listStyle;
  final String? displayName;
  final int? defaultOutlineLevel;

  final Map<String, String> text = {};
  final Map<String, String> paragraph = {};
  final Map<String, String> cell = {};
  final Map<String, String> column = {};
  final Map<String, String> row = {};
  final Map<String, String> table = {};
  final Map<String, String> graphic = {};
  final Map<String, String> drawingPage = {};
  final Map<String, String> section = {};

  void readProperties(XmlElement style) {
    for (final p in oKids(style)) {
      final bag = switch (p.name.local) {
        'text-properties' => text,
        'paragraph-properties' => paragraph,
        'table-cell-properties' => cell,
        'table-column-properties' => column,
        'table-row-properties' => row,
        'table-properties' => table,
        'graphic-properties' => graphic,
        'drawing-page-properties' => drawingPage,
        'section-properties' => section,
        _ => null,
      };
      if (bag == null) continue;
      for (final a in p.attributes) {
        bag[a.name.local] = a.value;
      }
      if (identical(bag, paragraph)) {
        // `style:tab-stops`: "position:type:leader" entries; a derived style's
        // list replaces the inherited one.
        final stops = oKid(p, 'tab-stops');
        if (stops != null) {
          bag['@tabs'] = [
            for (final t in oKids(stops))
              if (t.name.local == 'tab-stop')
                '${oAttr(t, 'position') ?? ''}:${oAttr(t, 'type') ?? 'left'}:'
                    '${oAttr(t, 'leader-text') ?? oAttr(t, 'leader-style') ?? ''}',
          ].join(';');
        }
      }
      if (identical(bag, section)) {
        final cols = oKid(p, 'columns');
        if (cols != null) {
          bag['@columns'] =
              '${oAttr(cols, 'column-count') ?? '1'}:'
              '${oAttr(cols, 'column-gap') ?? ''}:'
              '${oKid(cols, 'column-sep') != null ? 1 : 0}';
        }
      }
    }
  }
}

/// A level of a `text:list-style`.
class OdfListLevel {
  const OdfListLevel({
    required this.level,
    required this.bullet,
    this.bulletChar = '•',
    this.numFormat = '1',
    this.prefix = '',
    this.suffix = '',
    this.start = 1,
    this.displayLevels = 1,
    this.marginLeftPt = 0,
    this.indentPt = 0,
  });

  final int level;
  final bool bullet;
  final String bulletChar;

  /// `style:num-format`: `1`, `a`, `A`, `i`, `I` (empty: no number).
  final String numFormat;
  final String prefix;
  final String suffix;
  final int start;
  final int displayLevels;

  /// Left edge of the item text and the (negative) first-line offset, in
  /// points, from `style:list-level-properties`.
  final double marginLeftPt;
  final double indentPt;
}

/// A `style:page-layout`.
class OdfPageLayout {
  const OdfPageLayout({
    this.widthPt = 612,
    this.heightPt = 792,
    this.marginTopPt = 56.7,
    this.marginBottomPt = 56.7,
    this.marginLeftPt = 56.7,
    this.marginRightPt = 56.7,
    this.headerHeightPt,
    this.footerHeightPt,
    this.headerGapPt = 0,
    this.footerGapPt = 0,
    this.backgroundColorHex,
    this.columnCount = 1,
    this.columnGapPt = 0,
    this.columnSeparator = false,
  });

  final double widthPt;
  final double heightPt;
  final double marginTopPt;
  final double marginBottomPt;
  final double marginLeftPt;
  final double marginRightPt;
  final double? headerHeightPt;
  final double? footerHeightPt;
  final double headerGapPt;
  final double footerGapPt;
  final String? backgroundColorHex;

  /// `style:columns` of the page layout.
  final int columnCount;
  final double columnGapPt;
  final bool columnSeparator;
}

/// A `style:master-page`: its page layout, its header/footer content and (for
/// presentations) its shapes.
class OdfMasterPage {
  OdfMasterPage(this.name, this.layoutName, this.element, this.styleName);

  final String name;
  final String? layoutName;
  final XmlElement element;

  /// `draw:style-name` (the master's drawing-page style, for backgrounds).
  final String? styleName;
}

/// The styles of one document part, with inheritance.
///
/// Built from the **common** styles of `styles.xml` plus the **automatic**
/// styles of the part being read: `content.xml` has its own (`P1`, `T1`, ...)
/// and so does `styles.xml` (for master pages), and the same name may mean
/// different things in the two.
class OdfStyles {
  OdfStyles._();

  final Map<String, OdfStyle> _styles = {};
  final Map<String, OdfStyle> _defaults = {};
  final Map<String, List<OdfListLevel>> lists = {};
  final Map<String, OdfPageLayout> pageLayouts = {};
  final Map<String, OdfMasterPage> masterPages = {};
  final List<String> masterOrder = [];
  final Map<String, String> fontFaces = {};

  /// `style:style` of [family] named [name] (null when absent).
  OdfStyle? find(String family, String? name) =>
      name == null ? null : _styles['$family|$name'];

  /// Builds the registry: common styles and fonts from [common] (the
  /// `styles.xml` document, may be null), automatic styles from [auto].
  static OdfStyles build({XmlDocument? common, required XmlDocument auto}) {
    final s = OdfStyles._();
    if (common != null) {
      s._fonts(common.rootElement);
      s._readSection(oKid(common.rootElement, 'styles'), common: true);
      s._readMasterStyles(oKid(common.rootElement, 'master-styles'));
    }
    s._fonts(auto.rootElement);
    s._readSection(oKid(auto.rootElement, 'automatic-styles'), common: false);
    if (common != null && !identical(common, auto)) {
      // Page layouts of styles.xml are needed whichever part is read.
      s._readSection(
        oKid(common.rootElement, 'automatic-styles'),
        common: false,
        onlyLayouts: true,
      );
    }
    return s;
  }

  void _fonts(XmlElement root) {
    for (final f in oKids(oKid(root, 'font-face-decls'), 'font-face')) {
      final name = oAttr(f, 'name');
      var family = oAttr(f, 'font-family');
      if (name == null) continue;
      family = family?.replaceAll("'", '').trim();
      fontFaces[name] = (family == null || family.isEmpty) ? name : family;
    }
  }

  void _readMasterStyles(XmlElement? ms) {
    for (final m in oKids(ms, 'master-page')) {
      final name = oAttr(m, 'name');
      if (name == null) continue;
      masterPages[name] = OdfMasterPage(
        name,
        oAttr(m, 'page-layout-name'),
        m,
        oAttr(m, 'style-name'),
      );
      masterOrder.add(name);
    }
  }

  void _readSection(
    XmlElement? section, {
    required bool common,
    bool onlyLayouts = false,
  }) {
    if (section == null) return;
    for (final e in oKids(section)) {
      switch (e.name.local) {
        case 'page-layout':
          _pageLayout(e);
        case 'style' when !onlyLayouts:
          final family = oAttr(e, 'family');
          final name = oAttr(e, 'name');
          if (family == null || name == null) continue;
          final st = OdfStyle(
            family: family,
            name: name,
            parent: oAttr(e, 'parent-style-name'),
            masterPage: oAttr(e, 'master-page-name'),
            listStyle: oAttr(e, 'list-style-name'),
            displayName: oAttr(e, 'display-name'),
            defaultOutlineLevel: int.tryParse(
              oAttr(e, 'default-outline-level') ?? '',
            ),
          )..readProperties(e);
          _styles['$family|$name'] = st;
        case 'default-style' when !onlyLayouts:
          final family = oAttr(e, 'family');
          if (family == null) continue;
          final st = OdfStyle(family: family, name: '')..readProperties(e);
          _defaults[family] = st;
        case 'list-style' when !onlyLayouts:
          final name = oAttr(e, 'name');
          if (name != null) lists[name] = _listLevels(e);
      }
    }
  }

  void _pageLayout(XmlElement e) {
    final name = oAttr(e, 'name');
    if (name == null) return;
    final props = oKid(e, 'page-layout-properties');
    double len(String attr, double d) => oLength(oAttr(props, attr)) ?? d;
    final header = oKid(oKid(e, 'header-style'), 'header-footer-properties');
    final footer = oKid(oKid(e, 'footer-style'), 'header-footer-properties');
    pageLayouts[name] = OdfPageLayout(
      widthPt: len('page-width', 612),
      heightPt: len('page-height', 792),
      marginTopPt: len('margin-top', 56.7),
      marginBottomPt: len('margin-bottom', 56.7),
      marginLeftPt: len('margin-left', 56.7),
      marginRightPt: len('margin-right', 56.7),
      headerHeightPt: oLength(
        oAttr(header, 'min-height') ?? oAttr(header, 'height'),
      ),
      footerHeightPt: oLength(
        oAttr(footer, 'min-height') ?? oAttr(footer, 'height'),
      ),
      headerGapPt: oLength(oAttr(header, 'margin-bottom')) ?? 0,
      footerGapPt: oLength(oAttr(footer, 'margin-top')) ?? 0,
      backgroundColorHex: oAttr(props, 'background-color'),
      columnCount:
          int.tryParse(oAttr(oKid(props, 'columns'), 'column-count') ?? '') ??
          1,
      columnGapPt: oLength(oAttr(oKid(props, 'columns'), 'column-gap')) ?? 0,
      columnSeparator: oKid(oKid(props, 'columns'), 'column-sep') != null,
    );
  }

  List<OdfListLevel> _listLevels(XmlElement list) {
    final out = <OdfListLevel>[];
    for (final l in oKids(list)) {
      final kind = l.name.local;
      if (!kind.startsWith('list-level-style')) continue;
      final level = int.tryParse(oAttr(l, 'level') ?? '') ?? (out.length + 1);
      final props = oKid(l, 'list-level-properties');
      final align = oKid(props, 'list-level-label-alignment');
      double left = 0, indent = 0;
      if (align != null) {
        left = oLength(oAttr(align, 'margin-left')) ?? 0;
        indent = oLength(oAttr(align, 'text-indent')) ?? 0;
      } else {
        final before = oLength(oAttr(props, 'space-before')) ?? 0;
        final min = oLength(oAttr(props, 'min-label-width')) ?? 0;
        left = before + min;
        indent = -min;
      }
      final isBullet = kind != 'list-level-style-number';
      out.add(
        OdfListLevel(
          level: level,
          bullet: isBullet,
          bulletChar: _bullet(oAttr(l, 'bullet-char')),
          numFormat: oAttr(l, 'num-format') ?? '1',
          prefix: oAttr(l, 'num-prefix') ?? '',
          suffix: oAttr(l, 'num-suffix') ?? '',
          start: int.tryParse(oAttr(l, 'start-value') ?? '') ?? 1,
          displayLevels: int.tryParse(oAttr(l, 'display-levels') ?? '') ?? 1,
          marginLeftPt: left,
          indentPt: indent,
        ),
      );
    }
    return out;
  }

  static String _bullet(String? c) {
    if (c == null || c.isEmpty) return '•';
    final u = c.runes.first;
    // Private-use (Symbol/Wingdings) bullets have no glyph: use a bullet.
    if (u >= 0xE000 && u <= 0xF8FF) return '•';
    return String.fromCharCode(u);
  }

  /// The merged properties of [family] style [name]: the family default, then
  /// the parent chain from its root to the style itself.
  ({
    Map<String, String> text,
    Map<String, String> paragraph,
    Map<String, String> cell,
    Map<String, String> graphic,
    OdfStyle? style,
  })
  resolve(String family, String? name) {
    final chain = <OdfStyle>[];
    var cur = find(family, name);
    final seen = <String>{};
    while (cur != null && seen.add(cur.name)) {
      chain.add(cur);
      cur = find(family, cur.parent);
    }
    final text = <String, String>{};
    final paragraph = <String, String>{};
    final cell = <String, String>{};
    final graphic = <String, String>{};
    final d = _defaults[family];
    if (d != null) {
      text.addAll(d.text);
      paragraph.addAll(d.paragraph);
      cell.addAll(d.cell);
      graphic.addAll(d.graphic);
    }
    for (final st in chain.reversed) {
      text.addAll(st.text);
      paragraph.addAll(st.paragraph);
      cell.addAll(st.cell);
      graphic.addAll(st.graphic);
    }
    return (
      text: text,
      paragraph: paragraph,
      cell: cell,
      graphic: graphic,
      style: chain.isEmpty ? null : chain.first,
    );
  }

  /// The `style:master-page-name` a paragraph style (or an ancestor) sets.
  String? masterPageOf(String? paragraphStyle) {
    var cur = find('paragraph', paragraphStyle);
    final seen = <String>{};
    while (cur != null && seen.add(cur.name)) {
      if (cur.masterPage != null && cur.masterPage!.isNotEmpty) {
        return cur.masterPage;
      }
      cur = find('paragraph', cur.parent);
    }
    return null;
  }

  /// The `style:list-style-name` a paragraph style (or an ancestor) sets.
  String? listStyleOf(String? paragraphStyle) {
    var cur = find('paragraph', paragraphStyle);
    final seen = <String>{};
    while (cur != null && seen.add(cur.name)) {
      if (cur.listStyle != null) return cur.listStyle;
      cur = find('paragraph', cur.parent);
    }
    return null;
  }

  /// The family name for font name [name] (`style:font-name` indirection).
  String? fontFamily(Map<String, String> text) {
    final direct = text['font-family'];
    if (direct != null && direct.isNotEmpty) {
      return direct.replaceAll("'", '').split(',').first.trim();
    }
    final ref = text['font-name'];
    if (ref != null) return fontFaces[ref] ?? ref;
    return null;
  }
}
