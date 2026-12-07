"""Convert the SC outlines of Noto Sans CJK to an offline PDF TrueType font."""
import sys
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTCollection

font = TTCollection(sys.argv[1], lazy=True).fonts[2]
source_map = font.getBestCmap()
# All mapped BMP characters (including CJK Basic + Extension A, Kana,
# Hangul, Latin, punctuation, mathematical/technical signs).
cmap = {cp: glyph for cp, glyph in source_map.items() if 0x20 <= cp < 0x10000}
order = ['.notdef', *sorted(set(cmap.values()) - {'.notdef'})]
glyphs = font.getGlyphSet()
outlines = {}
for name in order:
    pen = TTGlyphPen(None)
    glyphs[name].draw(Cu2QuPen(pen, max_err=1.0, reverse_direction=True))
    outlines[name] = pen.glyph()
builder = FontBuilder(font['head'].unitsPerEm, isTTF=True)
builder.setupGlyphOrder(order)
builder.setupCharacterMap(cmap)
builder.setupGlyf(outlines)
# Derive the left side bearing from the converted outline; the original
# advance widths are retained so both the layout and extractor agree.
metrics = {name: (font['hmtx'][name][0], getattr(outlines[name], 'xMin', 0))
           for name in order}
builder.setupHorizontalMetrics(metrics)
builder.setupHorizontalHeader(ascent=880, descent=-120, lineGap=90)
builder.setupNameTable({
    'familyName': 'GlassSeek Document Sans',
    'styleName': 'Regular',
    'uniqueFontIdentifier': 'GlassSeekDocumentSans-Regular',
    'fullName': 'GlassSeek Document Sans Regular',
    'psName': 'GlassSeekDocumentSans-Regular',
    'version': 'Version 1.000',
    'copyright': font['name'].getDebugName(0) or 'Adobe',
    'licenseDescription': 'SIL Open Font License, Version 1.1',
    'licenseInfoURL': 'https://openfontlicense.org/',
})
builder.setupOS2(sTypoAscender=880, sTypoDescender=-120, sTypoLineGap=90,
                 usWinAscent=1160, usWinDescent=288, fsType=0)
builder.setupPost()
builder.font['head'].created = builder.font['head'].modified = font['head'].created
builder.font.recalcTimestamp = False
builder.save(sys.argv[2])
print(f'{len(cmap)} mappings, {len(order)} glyphs')
