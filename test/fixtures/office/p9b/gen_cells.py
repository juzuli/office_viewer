#!/usr/bin/env python3
"""Generates p9b_cells.xlsx: a sheet with frozen panes, no gridlines, rotated
and indented text, shrink-to-fit, wrapped rows, dashed/dotted/double borders,
patterned fills, conditional formats (cell rules, colour scale, data bars,
icon sets), a picture and a text shape.

Hand-written SpreadsheetML (standard library only). Run: python3 gen_cells.py
"""
import os
import struct
import zipfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
NS = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'
R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'
A = 'http://schemas.openxmlformats.org/drawingml/2006/main'
XDR = 'http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing'


def png(w, h, rgb_fn):
    raw = b''.join(b'\x00' + b''.join(bytes(rgb_fn(x, y)) for x in range(w)) for y in range(h))

    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', zlib.crc32(t + d) & 0xFFFFFFFF)

    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


# A small gradient picture.
picture = png(48, 32, lambda x, y: (40 + x * 4, 120, 255 - y * 6))

# Styles: index = cellXfs position.
fonts = [
    '<font><sz val="11"/><name val="Calibri"/></font>',
    '<font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>',
]
fills = [
    '<fill><patternFill patternType="none"/></fill>',
    '<fill><patternFill patternType="gray125"/></fill>',
    '<fill><patternFill patternType="solid"><fgColor rgb="FF4472C4"/></patternFill></fill>',
    '<fill><patternFill patternType="darkDown"><fgColor rgb="FF7F7F7F"/><bgColor rgb="FFFFFFFF"/></patternFill></fill>',
    '<fill><patternFill patternType="lightGrid"><fgColor rgb="FF2F75B5"/><bgColor rgb="FFDDEBF7"/></patternFill></fill>',
    '<fill><patternFill patternType="mediumGray"><fgColor rgb="FF000000"/><bgColor rgb="FFFFFFFF"/></patternFill></fill>',
]
borders = [
    '<border><left/><right/><top/><bottom/><diagonal/></border>',
    '<border><left style="dashed"><color rgb="FF000000"/></left><right style="dashed"><color rgb="FF000000"/></right>'
    '<top style="dashed"><color rgb="FF000000"/></top><bottom style="dashed"><color rgb="FF000000"/></bottom><diagonal/></border>',
    '<border><left style="dotted"><color theme="4"/></left><right style="dotted"><color theme="4"/></right>'
    '<top style="dotted"><color theme="4"/></top><bottom style="dotted"><color theme="4"/></bottom><diagonal/></border>',
    '<border><left style="double"><color indexed="10"/></left><right style="double"><color indexed="10"/></right>'
    '<top style="double"><color indexed="10"/></top><bottom style="double"><color indexed="10"/></bottom><diagonal/></border>',
]
xfs = [
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>',  # 0 plain
    '<xf numFmtId="0" fontId="1" fillId="2" borderId="0" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf>',  # 1 header
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="90" horizontal="center"/></xf>',  # 2 rot 90
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="45"/></xf>',  # 3 rot 45
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment textRotation="255" horizontal="center"/></xf>',  # 4 stacked
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment horizontal="left" indent="2"/></xf>',  # 5 indent
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment shrinkToFit="1"/></xf>',  # 6 shrink
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" applyAlignment="1"><alignment wrapText="1" vertical="top"/></xf>',  # 7 wrap
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="1"/>',  # 8 dashed
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="2"/>',  # 9 dotted
    '<xf numFmtId="0" fontId="0" fillId="0" borderId="3"/>',  # 10 double
    '<xf numFmtId="0" fontId="0" fillId="3" borderId="0"/>',  # 11 darkDown
    '<xf numFmtId="0" fontId="0" fillId="4" borderId="0"/>',  # 12 lightGrid
    '<xf numFmtId="0" fontId="0" fillId="5" borderId="0"/>',  # 13 mediumGray
]
dxfs = [
    '<dxf><font><b/><color rgb="FF9C0006"/></font><fill><patternFill><bgColor rgb="FFFFC7CE"/></patternFill></fill></dxf>',
    '<dxf><font><color rgb="FF006100"/></font><fill><patternFill><bgColor rgb="FFC6EFCE"/></patternFill></fill></dxf>',
]
styles = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><styleSheet xmlns="%s">'
          '<fonts count="%d">%s</fonts><fills count="%d">%s</fills><borders count="%d">%s</borders>'
          '<cellXfs count="%d">%s</cellXfs><dxfs count="%d">%s</dxfs></styleSheet>' % (
              NS, len(fonts), ''.join(fonts), len(fills), ''.join(fills), len(borders), ''.join(borders),
              len(xfs), ''.join(xfs), len(dxfs), ''.join(dxfs)))


def s(ref, text, st=0):
    return '<c r="%s" s="%d" t="inlineStr"><is><t>%s</t></is></c>' % (ref, st, text)


def n(ref, v, st=0):
    return '<c r="%s" s="%d"><v>%s</v></c>' % (ref, st, v)


rows = {}


def put(r, cell):
    rows.setdefault(r, []).append(cell)


# Row 1: frozen header.
for i, h in enumerate(['Item', 'Q1', 'Q2', 'Q3', 'Q4', 'Trend', 'Rating', 'Notes']):
    put(1, s('%s1' % 'ABCDEFGH'[i], h, 1))
# Rows 2..13: data.
items = ['North', 'South', 'East', 'West', 'Central', 'Online', 'Retail', 'Export', 'Wholesale', 'Partners', 'Direct', 'Other']
for i, name in enumerate(items):
    r = i + 2
    put(r, s('A%d' % r, name))
    for j, col in enumerate('BCDE'):
        put(r, n('%s%d' % (col, r), 20 + (i * 7 + j * 13) % 80))
    put(r, n('F%d' % r, 10 + (i * 11) % 90))
    put(r, n('G%d' % r, 1 + (i * 5) % 9))
# Style showcase in column I..N on rows 2..8.
put(2, s('I2', 'Rotated 90', 2))
put(2, s('J2', 'Rotated 45', 3))
put(2, s('K2', 'Stacked', 4))
put(3, s('I3', 'Indent 2', 5))
put(3, s('J3', 'A long label that has to shrink to fit', 6))
put(3, s('K3', 'Wrapped text that grows the row because it has no stored height', 7))
put(5, s('I5', 'Dashed', 8))
put(5, s('J5', 'Dotted', 9))
put(5, s('K5', 'Double', 10))
put(7, s('I7', 'darkDown', 11))
put(7, s('J7', 'lightGrid', 12))
put(7, s('K7', 'mediumGray', 13))

row_xml = []
for r in sorted(rows):
    attrs = ''
    if r == 2:
        attrs = ' ht="54" customHeight="1"'
    cells = rows[r]
    cells.sort(key=lambda c: (len(c.split('"')[1].rstrip('0123456789')), c.split('"')[1].rstrip('0123456789')))
    row_xml.append('<row r="%d"%s>%s</row>' % (r, attrs, ''.join(cells)))

cf = (
    '<conditionalFormatting sqref="B2:B13"><cfRule type="cellIs" dxfId="0" priority="1" operator="greaterThan"><formula>70</formula></cfRule></conditionalFormatting>'
    '<conditionalFormatting sqref="C2:C13"><cfRule type="colorScale" priority="2"><colorScale><cfvo type="min"/><cfvo type="percentile" val="50"/><cfvo type="max"/>'
    '<color rgb="FFF8696B"/><color rgb="FFFFEB84"/><color rgb="FF63BE7B"/></colorScale></cfRule></conditionalFormatting>'
    '<conditionalFormatting sqref="D2:D13"><cfRule type="expression" dxfId="1" priority="3"><formula>MOD(ROW(),2)=0</formula></cfRule></conditionalFormatting>'
    '<conditionalFormatting sqref="F2:F13"><cfRule type="dataBar" priority="4"><dataBar><cfvo type="min"/><cfvo type="max"/><color rgb="FF638EC6"/></dataBar></cfRule></conditionalFormatting>'
    '<conditionalFormatting sqref="G2:G13"><cfRule type="iconSet" priority="5"><iconSet iconSet="3Arrows"><cfvo type="percent" val="0"/><cfvo type="percent" val="33"/><cfvo type="percent" val="67"/></iconSet></cfRule></conditionalFormatting>'
)

sheet = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
         '<worksheet xmlns="%s" xmlns:r="%s"><sheetViews><sheetView showGridLines="0" workbookViewId="0">'
         '<pane xSplit="1" ySplit="1" topLeftCell="B2" activePane="bottomRight" state="frozen"/></sheetView></sheetViews>'
         '<cols><col min="1" max="1" width="12" customWidth="1"/><col min="2" max="7" width="9" customWidth="1"/>'
         '<col min="8" max="8" width="10" customWidth="1"/><col min="9" max="11" width="14" customWidth="1"/></cols>'
         '<sheetData>%s</sheetData>%s<drawing r:id="rId1"/></worksheet>' % (NS, R, ''.join(row_xml), cf))

drawing = (
    '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    '<xdr:wsDr xmlns:xdr="%s" xmlns:a="%s" xmlns:r="%s">'
    '<xdr:twoCellAnchor><xdr:from><xdr:col>8</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>9</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>'
    '<xdr:to><xdr:col>10</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>14</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>'
    '<xdr:pic><xdr:nvPicPr><xdr:cNvPr id="2" name="Picture"/><xdr:cNvPicPr/></xdr:nvPicPr>'
    '<xdr:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>'
    '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></a:xfrm><a:prstGeom prst="rect"/></xdr:spPr></xdr:pic><xdr:clientData/></xdr:twoCellAnchor>'
    '<xdr:twoCellAnchor><xdr:from><xdr:col>10</xdr:col><xdr:colOff>100000</xdr:colOff><xdr:row>9</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from>'
    '<xdr:to><xdr:col>11</xdr:col><xdr:colOff>600000</xdr:colOff><xdr:row>12</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>'
    '<xdr:sp macro="" textlink=""><xdr:nvSpPr><xdr:cNvPr id="3" name="Callout"/><xdr:cNvSpPr/></xdr:nvSpPr>'
    '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/></a:xfrm><a:prstGeom prst="roundRect"><a:avLst/></a:prstGeom>'
    '<a:solidFill><a:srgbClr val="ED7D31"/></a:solidFill><a:ln w="12700"><a:solidFill><a:srgbClr val="843C0C"/></a:solidFill></a:ln></xdr:spPr>'
    '<xdr:txBody><a:bodyPr anchor="ctr"/><a:lstStyle/><a:p><a:pPr algn="ctr"/><a:r><a:rPr lang="en-US" sz="1200" b="1">'
    '<a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill></a:rPr><a:t>Text shape</a:t></a:r></a:p></xdr:txBody></xdr:sp><xdr:clientData/></xdr:twoCellAnchor>'
    '</xdr:wsDr>' % (XDR, A, R))


def rels(items):
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">%s</Relationships>'
            % ''.join('<Relationship Id="%s" Type="%s/%s" Target="%s"/>' % (i, R, t, tg) for i, t, tg in items))


ct = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/>'
      '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
      '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
      '<Override PartName="/xl/drawings/drawing1.xml" ContentType="application/vnd.openxmlformats-officedocument.drawing+xml"/>'
      '</Types>')

parts = {
    '[Content_Types].xml': ct,
    '_rels/.rels': rels([('rId1', 'officeDocument', 'xl/workbook.xml')]),
    'xl/workbook.xml': ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="%s" xmlns:r="%s">'
                        '<sheets><sheet name="Showcase" sheetId="1" r:id="rId1"/></sheets></workbook>' % (NS, R)),
    'xl/_rels/workbook.xml.rels': rels([('rId1', 'worksheet', 'worksheets/sheet1.xml'), ('rId2', 'styles', 'styles.xml')]),
    'xl/styles.xml': styles,
    'xl/worksheets/sheet1.xml': sheet,
    'xl/worksheets/_rels/sheet1.xml.rels': rels([('rId1', 'drawing', '../drawings/drawing1.xml')]),
    'xl/drawings/drawing1.xml': drawing,
    'xl/drawings/_rels/drawing1.xml.rels': rels([('rId1', 'image', '../media/image1.png')]),
    'xl/media/image1.png': picture,
}
out = os.path.join(HERE, 'p9b_cells.xlsx')
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for name, data in parts.items():
        z.writestr(name, data)
print('wrote', out)
