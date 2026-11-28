import 'dart:typed_data';

import 'ppt_writer.dart';

/// The synthetic PowerPoint 97-2003 decks committed under
/// `test/fixtures/legacy/synthetic/` (see its PROVENANCE.md). They are built by
/// the test PPT writer, so they cover what the single real fixture (Apache POI
/// `pictures.ppt`, pictures only) does not: placeholder and outline text,
/// styled runs, Unicode, groups, hidden slides and several edits.
///
/// Regenerate the files with:
///
///   GENERATE_PPT_FIXTURES=1 flutter test \
///     test/engines/office/legacy/ppt/generate_ppt_fixtures_test.dart
Map<String, Uint8List> syntheticPptFixtures() => {
  'text_deck.ppt': _textDeck(),
  'shapes_deck.ppt': _shapesDeck(),
};

const _titleBox = (576, 288, 5184, 1152);
const _bodyBox = (576, 1440, 5184, 3744);

MasterSpec _master() => MasterSpec(
  scheme: [
    0xFFFFFF,
    0x000000,
    0x808080,
    0x000000,
    0x99CC99,
    0x333399,
    0x3333CC,
    0xB2B2B2,
  ],
  styles: [
    txMasterStyle(0, [
      (
        pf(align: 1),
        cf(size: 40, bold: true, fontRef: 0, color: colorIdx(scheme: 3)),
      ),
    ]),
    txMasterStyle(1, [
      (
        pf(
          bullet: true,
          bulletChar: 0x2022,
          leftMargin: 270,
          indent: 0,
          align: 0,
        ),
        cf(size: 28, fontRef: 0, color: colorIdx(scheme: 1)),
      ),
      (pf(leftMargin: 540, bulletChar: 0x2013), cf(size: 24)),
    ]),
    txMasterStyle(4, [(pf(), cf(size: 18, fontRef: 0))]),
  ],
  shapes: [
    ShapeSpec(type: 1, anchor: _titleBox, placeholderId: 0x01),
    ShapeSpec(type: 1, anchor: _bodyBox, placeholderId: 0x02),
  ],
);

Uint8List _textDeck() {
  // 'Plain bold italic underlined text': 33 characters, runs cover 34.
  final styled = styleTextProp(
    [(34, 0, pf(align: 0))],
    [
      (6, cf(size: 20)),
      (5, cf(size: 20, bold: true)),
      (7, cf(size: 20, italic: true, color: colorIdx(rgbValue: (200, 0, 0)))),
      (16, cf(size: 20, underline: true)),
    ],
  );
  return buildPpt(
    PptDoc(
      fonts: const ['Arial', 'Times New Roman'],
      master: _master(),
      hyperlinks: const [HyperlinkSpec(1, target: 'https://example.com/docs')],
      slides: [
        SlideSpec(
          outline: const [
            TextSpec('Quarterly review', textType: 0),
            TextSpec(
              'Revenue grew twelve percent\rCosts stayed flat\rHeadcount is up by four',
              textType: 1,
            ),
          ],
          shapes: [
            ShapeSpec(
              type: 1,
              anchor: _titleBox,
              placeholderId: 0x0D,
              outlineIndex: 0,
            ),
            ShapeSpec(
              type: 1,
              anchor: _bodyBox,
              placeholderId: 0x0E,
              outlineIndex: 1,
            ),
            ShapeSpec.textBox((
              576,
              3888,
              5184,
              4176,
            ), const TextSpec('Prepared by the finance team')),
          ],
        ),
        SlideSpec(
          shapes: [
            ShapeSpec.textBox((
              576,
              576,
              5184,
              1152,
            ), TextSpec('Plain bold italic underlined text', style: styled)),
            ShapeSpec.textBox((
              576,
              1440,
              5184,
              2016,
            ), const TextSpec('café crème 你好 € 100', unicode: true)),
            ShapeSpec(
              type: 1,
              anchor: (576, 2304, 3456, 3168),
              props: [
                Prop(0x0181, rgb(255, 204, 0)),
                const Prop(0x01BF, 0x00110011),
                Prop(0x01C0, rgb(0, 0, 0)),
                const Prop(0x01FF, 0x00080008),
              ],
              text: const TextSpec('Text inside a rectangle'),
            ),
            ShapeSpec(
              type: 3,
              anchor: (3744, 2304, 5184, 3168),
              props: [
                Prop(0x0181, rgb(0, 128, 255)),
                const Prop(0x01BF, 0x00110011),
              ],
            ),
          ],
        ),
        SlideSpec(
          hidden: true,
          shapes: [
            ShapeSpec.textBox((
              576,
              576,
              5184,
              1152,
            ), const TextSpec('This slide is hidden')),
          ],
        ),
        SlideSpec(
          shapes: [
            ShapeSpec(
              anchor: (576, 576, 2880, 2304),
              groupSpace: (0, 0, 2304, 1728),
              children: [
                ShapeSpec(
                  type: 1,
                  childAnchor: (0, 0, 1152, 864),
                  props: [
                    Prop(0x0181, rgb(200, 200, 200)),
                    const Prop(0x01BF, 0x00110011),
                  ],
                  text: const TextSpec('Left'),
                ),
                ShapeSpec(
                  type: 1,
                  childAnchor: (1152, 864, 2304, 1728),
                  props: [
                    Prop(0x0181, rgb(150, 150, 255)),
                    const Prop(0x01BF, 0x00110011),
                  ],
                  text: const TextSpec('Right'),
                ),
              ],
            ),
            ShapeSpec.textBox((
              3168,
              576,
              5184,
              1152,
            ), const TextSpec('Linked text', links: [(0, 6, 1)])),
          ],
        ),
      ],
    ),
    edits: 2,
    editedSlide: 1,
  );
}

Uint8List _shapesDeck() => buildPpt(
  PptDoc(
    master: _master(),
    slides: [
      SlideSpec(
        shapes: [
          for (var i = 0; i < 12; i++)
            ShapeSpec(
              type: const [1, 2, 3, 4, 5, 6, 13, 66, 67, 68, 20, 96][i],
              anchor: (
                288 + (i % 4) * 1296,
                288 + (i ~/ 4) * 1008,
                288 + (i % 4) * 1296 + 1008,
                288 + (i ~/ 4) * 1008 + 720,
              ),
              flags: i.isOdd ? spFlipH : 0,
              props: [
                Prop(0x0181, rgb(20 * i, 255 - 20 * i, 128)),
                const Prop(0x01BF, 0x00110011),
                if (i % 3 == 0) Prop(0x0004, fixed(15.0 * i)),
              ],
            ),
        ],
      ),
    ],
  ),
);
