#!/usr/bin/env python3
"""Generates p9b_charts.xlsx: one sheet of data and seven charts covering the
chart types the viewer draws (horizontal and stacked bars, area, scatter,
doughnut, combo with a secondary axis, lines with markers).

Hand-written SpreadsheetML/DrawingML (standard library only); the structure
follows what Excel writes. Run: python3 gen_charts.py
"""
import os
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
C = 'http://schemas.openxmlformats.org/drawingml/2006/chart'
A = 'http://schemas.openxmlformats.org/drawingml/2006/main'
R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships'

months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun']
sales = [120, 150, 170, 160, 190, 210]
cost = [80, 95, 110, 105, 120, 130]
margin = [0.33, 0.37, 0.35, 0.34, 0.37, 0.38]


def strcache(vals):
    return ('<c:strCache><c:ptCount val="%d"/>' % len(vals) +
            ''.join('<c:pt idx="%d"><c:v>%s</c:v></c:pt>' % (i, v) for i, v in enumerate(vals)) +
            '</c:strCache>')


def numcache(vals, fmt='General'):
    return ('<c:numCache><c:formatCode>%s</c:formatCode><c:ptCount val="%d"/>' % (fmt, len(vals)) +
            ''.join('<c:pt idx="%d"><c:v>%s</c:v></c:pt>' % (i, v) for i, v in enumerate(vals)) +
            '</c:numCache>')


def ser(idx, name_ref, name, cat_ref, vals_ref, vals, sppr='', extra='', cats=months, fmt='General', xy=None):
    s = '<c:ser><c:idx val="%d"/><c:order val="%d"/>' % (idx, idx)
    s += '<c:tx><c:strRef><c:f>%s</c:f>%s</c:strRef></c:tx>' % (name_ref, strcache([name]))
    s += sppr + extra
    if xy:
        s += '<c:xVal><c:numRef><c:f>%s</c:f>%s</c:numRef></c:xVal>' % (cat_ref, numcache(xy))
        s += '<c:yVal><c:numRef><c:f>%s</c:f>%s</c:numRef></c:yVal>' % (vals_ref, numcache(vals, fmt))
    else:
        s += '<c:cat><c:strRef><c:f>%s</c:f>%s</c:strRef></c:cat>' % (cat_ref, strcache(cats))
        s += '<c:val><c:numRef><c:f>%s</c:f>%s</c:numRef></c:val>' % (vals_ref, numcache(vals, fmt))
    return s + '</c:ser>'


def fill(hexv):
    return '<c:spPr><a:solidFill><a:srgbClr val="%s"/></a:solidFill></c:spPr>' % hexv


def theme_fill(name):
    return '<c:spPr><a:solidFill><a:schemeClr val="%s"/></a:solidFill></c:spPr>' % name


def line(hexv, w=28575):
    return ('<c:spPr><a:ln w="%d" cap="rnd"><a:solidFill><a:srgbClr val="%s"/></a:solidFill><a:round/></a:ln></c:spPr>'
            % (w, hexv))


def title(text):
    return ('<c:title><c:tx><c:rich><a:bodyPr/><a:p><a:pPr><a:defRPr sz="1400" b="1"/></a:pPr>'
            '<a:r><a:rPr lang="en-US" sz="1400" b="1"/><a:t>%s</a:t></a:r></a:p></c:rich></c:tx>'
            '<c:overlay val="0"/></c:title>' % text)


def cat_ax(id_, cross, pos='b', delete=0):
    return ('<c:catAx><c:axId val="%d"/><c:scaling><c:orientation val="minMax"/></c:scaling>'
            '<c:delete val="%d"/><c:axPos val="%s"/><c:numFmt formatCode="General" sourceLinked="0"/>'
            '<c:majorTickMark val="none"/><c:minorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
            '<c:crossAx val="%d"/><c:crosses val="autoZero"/><c:auto val="1"/><c:lblAlgn val="ctr"/>'
            '<c:lblOffset val="100"/><c:noMultiLvlLbl val="0"/></c:catAx>' % (id_, delete, pos, cross))


def val_ax(id_, cross, pos='l', mn=None, mx=None, major=None, fmt=None, grid=True, crosses='autoZero',
           between='between'):
    scaling = '<c:scaling><c:orientation val="minMax"/>'
    if mx is not None:
        scaling += '<c:max val="%s"/>' % mx
    if mn is not None:
        scaling += '<c:min val="%s"/>' % mn
    scaling += '</c:scaling>'
    s = '<c:valAx><c:axId val="%d"/>%s<c:delete val="0"/><c:axPos val="%s"/>' % (id_, scaling, pos)
    if grid:
        s += '<c:majorGridlines/>'
    if fmt:
        s += '<c:numFmt formatCode="%s" sourceLinked="0"/>' % fmt
    s += ('<c:majorTickMark val="none"/><c:minorTickMark val="none"/><c:tickLblPos val="nextTo"/>'
          '<c:crossAx val="%d"/><c:crosses val="%s"/><c:crossBetween val="%s"/>' % (cross, crosses, between))
    if major:
        s += '<c:majorUnit val="%s"/>' % major
    return s + '</c:valAx>'


def chart(plot, ttl=None, legend='b'):
    leg = '<c:legend><c:legendPos val="%s"/><c:overlay val="0"/></c:legend>' % legend if legend else ''
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<c:chartSpace xmlns:c="%s" xmlns:a="%s" xmlns:r="%s"><c:roundedCorners val="0"/>'
            '<c:chart>%s<c:autoTitleDeleted val="%d"/><c:plotArea><c:layout/>%s</c:plotArea>'
            '%s<c:plotVisOnly val="1"/><c:dispBlanksAs val="gap"/></c:chart></c:chartSpace>' % (
                C, A, R, title(ttl) if ttl else '', 0 if ttl else 1, plot, leg))


D = 'Data!'
cat = D + '$A$2:$A$7'


def S(col):
    return D + '$%s$2:$%s$7' % (col, col)


def N(col):
    return D + '$%s$1' % col


labels_on = ('<c:dLbls><c:showLegendKey val="0"/><c:showVal val="1"/><c:showCatName val="0"/>'
             '<c:showSerName val="0"/><c:showPercent val="0"/><c:showBubbleSize val="0"/></c:dLbls>')
percent_on = ('<c:dLbls><c:showLegendKey val="0"/><c:showVal val="0"/><c:showCatName val="0"/>'
              '<c:showSerName val="0"/><c:showPercent val="1"/><c:showBubbleSize val="0"/>'
              '<c:showLeaderLines val="1"/></c:dLbls>')

charts = []

# 1. horizontal clustered bars with data labels
charts.append(chart(
    '<c:barChart><c:barDir val="bar"/><c:grouping val="clustered"/><c:varyColors val="0"/>'
    + ser(0, N('B'), 'Sales', cat, S('B'), sales, theme_fill('accent1'), labels_on)
    + ser(1, N('C'), 'Cost', cat, S('C'), cost, theme_fill('accent2'), labels_on)
    + '<c:gapWidth val="80"/><c:axId val="101"/><c:axId val="102"/></c:barChart>'
    + cat_ax(101, 102, 'l') + val_ax(102, 101, 'b'), 'Horizontal bars', 'b'))

# 2. stacked columns
charts.append(chart(
    '<c:barChart><c:barDir val="col"/><c:grouping val="stacked"/><c:varyColors val="0"/>'
    + ser(0, N('B'), 'Sales', cat, S('B'), sales, fill('4472C4'))
    + ser(1, N('C'), 'Cost', cat, S('C'), cost, fill('ED7D31'))
    + '<c:gapWidth val="60"/><c:overlap val="100"/><c:axId val="201"/><c:axId val="202"/></c:barChart>'
    + cat_ax(201, 202) + val_ax(202, 201), 'Stacked columns', 'r'))

# 3. stacked area
charts.append(chart(
    '<c:areaChart><c:grouping val="stacked"/><c:varyColors val="0"/>'
    + ser(0, N('C'), 'Cost', cat, S('C'), cost, fill('A5A5A5'))
    + ser(1, N('B'), 'Sales', cat, S('B'), sales, fill('5B9BD5'))
    + '<c:axId val="301"/><c:axId val="302"/></c:areaChart>'
    + cat_ax(301, 302) + val_ax(302, 301, between='midCat'), 'Stacked area', 'b'))

# 4. scatter with markers only
charts.append(chart(
    '<c:scatterChart><c:scatterStyle val="lineMarker"/><c:varyColors val="0"/>'
    + ser(0, N('B'), 'Sales vs cost', D + '$C$2:$C$7', S('B'), sales,
          '<c:spPr><a:ln w="19050"><a:noFill/></a:ln></c:spPr>',
          '<c:marker><c:symbol val="diamond"/><c:size val="8"/><c:spPr><a:solidFill>'
          '<a:srgbClr val="70AD47"/></a:solidFill></c:spPr></c:marker>',
          xy=cost)
    + '<c:axId val="401"/><c:axId val="402"/></c:scatterChart>'
    + val_ax(401, 402, 'b', grid=False, between='midCat') + val_ax(402, 401, 'l'), 'Scatter', None))

# 5. doughnut with percent labels
charts.append(chart(
    '<c:doughnutChart><c:varyColors val="1"/>'
    + ser(0, N('B'), 'Sales', cat, S('B'), sales, '', percent_on)
    + '<c:firstSliceAng val="0"/><c:holeSize val="55"/></c:doughnutChart>', 'Doughnut', 'r'))

# 6. combo: clustered columns + line on a secondary axis
charts.append(chart(
    '<c:barChart><c:barDir val="col"/><c:grouping val="clustered"/><c:varyColors val="0"/>'
    + ser(0, N('B'), 'Sales', cat, S('B'), sales, fill('4472C4'))
    + ser(1, N('C'), 'Cost', cat, S('C'), cost, fill('ED7D31'))
    + '<c:gapWidth val="100"/><c:axId val="601"/><c:axId val="602"/></c:barChart>'
    + '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>'
    + ser(2, N('D'), 'Margin', cat, S('D'), margin, line('FFC000'),
          '<c:marker><c:symbol val="circle"/><c:size val="7"/><c:spPr><a:solidFill>'
          '<a:srgbClr val="FFC000"/></a:solidFill></c:spPr></c:marker>', fmt='0%')
    + '<c:marker val="1"/><c:axId val="603"/><c:axId val="604"/></c:lineChart>'
    + cat_ax(601, 602) + val_ax(602, 601, mn=0, mx=250, major=50, fmt='#,##0')
    + cat_ax(603, 604, delete=1)
    + val_ax(604, 603, 'r', mn=0, mx=0.5, major=0.1, fmt='0%', grid=False, crosses='max'),
    'Combo with secondary axis', 'b'))

# 7. lines with markers
charts.append(chart(
    '<c:lineChart><c:grouping val="standard"/><c:varyColors val="0"/>'
    + ser(0, N('B'), 'Sales', cat, S('B'), sales, line('4472C4'),
          '<c:marker><c:symbol val="square"/><c:size val="6"/></c:marker>' + labels_on)
    + ser(1, N('C'), 'Cost', cat, S('C'), cost, line('ED7D31'),
          '<c:marker><c:symbol val="none"/></c:marker>')
    + '<c:marker val="1"/><c:axId val="701"/><c:axId val="702"/></c:lineChart>'
    + cat_ax(701, 702) + val_ax(702, 701, mn=60, mx=240, major=30), 'Lines with markers', 't'))

# Anchors: two columns of charts.
anchors = []
for i in range(len(charts)):
    col = 5 + (i % 2) * 9
    row = (i // 2) * 17
    anchors.append(
        '<xdr:twoCellAnchor><xdr:from><xdr:col>%d</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>%d</xdr:row>'
        '<xdr:rowOff>0</xdr:rowOff></xdr:from><xdr:to><xdr:col>%d</xdr:col><xdr:colOff>0</xdr:colOff>'
        '<xdr:row>%d</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:to>'
        '<xdr:graphicFrame macro=""><xdr:nvGraphicFramePr><xdr:cNvPr id="%d" name="Chart %d"/>'
        '<xdr:cNvGraphicFramePr/></xdr:nvGraphicFramePr><xdr:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/>'
        '</xdr:xfrm><a:graphic><a:graphicData uri="%s"><c:chart xmlns:c="%s" xmlns:r="%s" r:id="rId%d"/>'
        '</a:graphicData></a:graphic></xdr:graphicFrame><xdr:clientData/></xdr:twoCellAnchor>'
        % (col, row, col + 8, row + 16, i + 2, i + 1, C, C, R, i + 1))

drawing = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
           '<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" '
           'xmlns:a="%s">%s</xdr:wsDr>' % (A, ''.join(anchors)))


def cell(ref, v, t=None, s=None):
    st = ' s="%d"' % s if s else ''
    if t == 's':
        return '<c r="%s" t="inlineStr"%s><is><t>%s</t></is></c>' % (ref, st, v)
    return '<c r="%s"%s><v>%s</v></c>' % (ref, st, v)


rows = ['<row r="1">' + cell('A1', 'Month', 's') + cell('B1', 'Sales', 's') + cell('C1', 'Cost', 's')
        + cell('D1', 'Margin', 's') + '</row>']
for i, m in enumerate(months):
    r = i + 2
    rows.append('<row r="%d">%s%s%s%s</row>' % (
        r, cell('A%d' % r, m, 's'), cell('B%d' % r, sales[i]), cell('C%d' % r, cost[i]),
        cell('D%d' % r, margin[i], s=1)))

sheet = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
         '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="%s">'
         '<sheetViews><sheetView workbookViewId="0" showGridLines="0"/></sheetViews>'
         '<cols><col min="1" max="4" width="9" customWidth="1"/></cols>'
         '<sheetData>%s</sheetData><drawing r:id="rId1"/></worksheet>' % (R, ''.join(rows)))

styles = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts>'
          '<fills count="2"><fill><patternFill patternType="none"/></fill>'
          '<fill><patternFill patternType="gray125"/></fill></fills>'
          '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
          '<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
          '<xf numFmtId="9" fontId="0" fillId="0" borderId="0"/></cellXfs></styleSheet>')

ct = ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/xl/workbook.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      '<Override PartName="/xl/worksheets/sheet1.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
      '<Override PartName="/xl/styles.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
      '<Override PartName="/xl/drawings/drawing1.xml" '
      'ContentType="application/vnd.openxmlformats-officedocument.drawing+xml"/>'
      + ''.join('<Override PartName="/xl/charts/chart%d.xml" '
                'ContentType="application/vnd.openxmlformats-officedocument.drawingml.chart+xml"/>' % (i + 1)
                for i in range(len(charts)))
      + '</Types>')


def rels(items):
    return ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">%s</Relationships>'
            % ''.join('<Relationship Id="%s" Type="%s/%s" Target="%s"/>' % (i, R, t, tg) for i, t, tg in items))


parts = {
    '[Content_Types].xml': ct,
    '_rels/.rels': rels([('rId1', 'officeDocument', 'xl/workbook.xml')]),
    'xl/workbook.xml': ('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                        '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
                        'xmlns:r="%s"><sheets><sheet name="Data" sheetId="1" r:id="rId1"/></sheets></workbook>' % R),
    'xl/_rels/workbook.xml.rels': rels([('rId1', 'worksheet', 'worksheets/sheet1.xml'),
                                        ('rId2', 'styles', 'styles.xml')]),
    'xl/styles.xml': styles,
    'xl/worksheets/sheet1.xml': sheet,
    'xl/worksheets/_rels/sheet1.xml.rels': rels([('rId1', 'drawing', '../drawings/drawing1.xml')]),
    'xl/drawings/drawing1.xml': drawing,
    'xl/drawings/_rels/drawing1.xml.rels': rels(
        [('rId%d' % (i + 1), 'chart', '../charts/chart%d.xml' % (i + 1)) for i in range(len(charts))]),
}
for i, c in enumerate(charts):
    parts['xl/charts/chart%d.xml' % (i + 1)] = c

out = os.path.join(HERE, 'p9b_charts.xlsx')
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for name, data in parts.items():
        z.writestr(name, data)
print('wrote', out)
