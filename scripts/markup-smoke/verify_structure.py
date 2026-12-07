"""Windows structural check for editable PDF annotations and the searchable text layer.

Run with no arguments for an independent PDF-format fixture. The Apple PDFKit
production methods have their own test in FlatlyCoreTests/PDFMarkupTests.swift.
"""
from io import BytesIO
from pypdf import PdfReader, PdfWriter
from pypdf.annotations import FreeText, Highlight
from pypdf.generic import (
    ArrayObject, DecodedStreamObject, DictionaryObject, FloatObject, NameObject,
    NumberObject, RectangleObject, TextStringObject,
)

def pack(writer):
    stream = BytesIO()
    writer.write(stream)
    return stream.getvalue()

def numbers(values):
    return ArrayObject([FloatObject(x) for x in values])

base = PdfWriter()
page = base.add_blank_page(width=420, height=595)
font = DictionaryObject({NameObject("/Type"): NameObject("/Font"),
                         NameObject("/Subtype"): NameObject("/Type1"),
                         NameObject("/BaseFont"): NameObject("/Helvetica")})
page[NameObject("/Resources")] = DictionaryObject({NameObject("/Font"): DictionaryObject({
    NameObject("/F1"): font
})})
contents = DecodedStreamObject()
contents.set_data(b"BT /F1 14 Tf 3 Tr 36 460 Td (Order PF-2071 617.35) Tj ET")
page[NameObject("/Contents")] = base._add_object(contents)
original = pack(base)

copy = PdfWriter(clone_from=BytesIO(original))
copy.add_annotation(0, FreeText(text="中国扫描件待核对", rect=(42, 350, 210, 388)))
copy.add_annotation(0, Highlight(rect=(36, 457, 179, 475),
                                quad_points=numbers([36, 475, 179, 475, 36, 457, 179, 457]),
                                highlight_color="fbea32", printing=True))
ink = DictionaryObject({NameObject("/Type"): NameObject("/Annot"),
                        NameObject("/Subtype"): NameObject("/Ink"),
                        NameObject("/Rect"): RectangleObject((40, 210, 150, 246)),
                        NameObject("/InkList"): ArrayObject([numbers([50, 215, 72, 242, 110, 219])]),
                        NameObject("/F"): NumberObject(4), NameObject("/C"): numbers([0.1, 0.2, 0.6])})
copy.add_annotation(0, ink)
first = pack(copy)
assert PdfReader(BytesIO(original)).pages[0].get("/Annots") is None
edited = PdfWriter(clone_from=BytesIO(first))
note = edited.pages[0]["/Annots"][0].get_object()
assert note["/Contents"] == "中国扫描件待核对"
note[NameObject("/Contents")] = TextStringObject("金额已复核")
final = PdfReader(BytesIO(pack(edited)))
page = final.pages[0]
assert "PF-2071 617.35" in page.extract_text()
assert b"3 Tr" in page.get_contents().get_data()
annotations = {a.get_object()["/Subtype"]: a.get_object() for a in page["/Annots"]}
assert set(annotations) == {"/Ink", "/Highlight", "/FreeText"}
assert annotations["/FreeText"]["/Contents"] == "金额已复核"
assert len(annotations["/Highlight"]["/QuadPoints"]) == 8
assert len(annotations["/Ink"]["/InkList"][0]) == 6
print("PASS: independent PDF structure fixture, original untouched, searchable invisible text, editable Chinese note, highlight and ink after two saves")
