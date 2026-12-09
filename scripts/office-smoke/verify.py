"""Read the real Swift-generated files with independent Office libraries.

Usage: python verify.py OUTPUT_DIR (requires python-docx, openpyxl, python-pptx).
"""
import csv
import sys
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED, ZIP_STORED
from xml.etree import ElementTree
from docx import Document
from openpyxl import load_workbook
from pptx import Presentation

root = Path(sys.argv[1])
for ext in ("docx", "xlsx", "pptx"):
    name = f"中文校对.{ext}"
    with ZipFile(root / name) as archive, ZipFile(root / ("原尺寸-" + name)) as stored:
        assert archive.testzip() is None and stored.testzip() is None
        assert stored.namelist() == archive.namelist()
        assert all(entry.compress_type == ZIP_STORED for entry in stored.infolist())
        if "--require-deflate" in sys.argv:
            assert any(entry.compress_type == ZIP_DEFLATED for entry in archive.infolist())
        for filename in archive.namelist():
            xml = archive.read(filename)
            assert stored.read(filename) == xml
            ElementTree.fromstring(xml)
for ext in ("csv", "txt"):
    name = f"中文校对.{ext}"
    with ZipFile(root / (name + ".zip")) as archive:
        assert archive.testzip() is None and archive.namelist() == [name]
        assert archive.read(name) == (root / name).read_bytes()
document = Document(root / "中文校对.docx")
texts = [p.text for p in document.paragraphs]
assert "申请人已核对本合同中的全部交付事项与履行日期。" in texts
assert any("设备 & 配件" in text for text in texts)
assert len(document.element.xpath(".//w:br[@w:type='page']")) == 1
workbook = load_workbook(root / "中文校对.xlsx")
assert workbook.sheetnames == ["第1页", "第2页"]
sheet = workbook["第2页"]
assert [cell.value for cell in sheet["2"]] == ["设备 & 配件", "00123", "89.00"]
assert [cell.value for cell in sheet["3"]] == ["工时", None, "45.00"]
assert sheet["A4"].data_type == "s" and sheet["A4"].value == "=1+1"
assert sheet["B4"].value == 'a,"b"\n第二行'
presentation = Presentation(root / "中文校对.pptx")
assert len(presentation.slides) == 2
editable_texts = [shape.text for shape in presentation.slides[1].shapes if shape.has_text_frame]
assert editable_texts == ["项目", "编码", "金额", "设备 & 配件", "00123", "89.00", "工时", "45.00"]
assert all(shape.width > 0 and shape.height > 0 for slide in presentation.slides for shape in slide.shapes)
with (root / "中文校对.csv").open(encoding="utf-8-sig", newline="") as input_file:
    csv_rows = list(csv.reader(input_file))
assert ["2", "工时", "", "45.00"] in csv_rows
assert ["2", "'=1+1", 'a,"b"\n第二行', "_x0041_"] in csv_rows
assert "\f" in (root / "中文校对.txt").read_text(encoding="utf-8")
print("PASS: package CRC/XML, Word paragraphs/page break, two Excel sheets, blank/leading-zero/formula-text cells, two editable slides, CSV and UTF-8 text")
