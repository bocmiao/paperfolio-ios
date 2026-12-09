import Foundation

extension OfficeWriter {
    private static let presentationNS = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static var slideNS: String {
        "xmlns:p=\"\(presentationNS)\" xmlns:a=\"\(drawing)\" xmlns:r=\"\(relationship)\""
    }
    private static let group = """
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="0" cy="0"/><a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/></a:xfrm></p:grpSpPr>
    """
    private static let colors = """
    <p:clrMap accent1="accent1" accent2="accent2" accent3="accent3" accent4="accent4" accent5="accent5" accent6="accent6" bg1="lt1" bg2="lt2" folHlink="folHlink" hlink="hlink" tx1="dk1" tx2="dk2"/>
    """

    static func presentation(_ pages: [OfficePage], compress: Bool) throws -> Data {
        let width = 9_144_000.0
        let ratio = pages.first?.imageAspectRatio ?? 1
        let height = width / min(3, max(0.3, ratio.isFinite ? ratio : 1))
        let emptyGroup = "<p:cSld><p:spTree>\(group)</p:spTree></p:cSld>"
        let master = "<p:sldMaster \(slideNS)>\(emptyGroup)\(colors)<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>"
        let layout = "<p:sldLayout \(slideNS) type=\"blank\" preserve=\"1\">\(emptyGroup)<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>"
        var parts = [
            ("ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster", master),
            ("ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout", layout),
            ("ppt/theme/theme1.xml", "theme", officeTheme),
            ("ppt/presProps.xml", "presentationml.presProps", "<p:presentationPr \(slideNS)/>")
        ]
        var links = [
            ("ppt/slideMasters/_rels/slideMaster1.xml.rels", rels([("slideLayout", "../slideLayouts/slideLayout1.xml"), ("theme", "../theme/theme1.xml")])),
            ("ppt/slideLayouts/_rels/slideLayout1.xml.rels", rels([("slideMaster", "../slideMasters/slideMaster1.xml")]))
        ]
        var pr: [(String, String)] = [("slideMaster", "slideMasters/slideMaster1.xml"), ("presProps", "presProps.xml")]
        var ids = ""
        for (i, page) in pages.enumerated() {
            let slideNo = i + 1
            ids += "<p:sldId id=\"\(256 + i)\" r:id=\"rId\(i + 3)\"/>"
            pr.append(("slide", "slides/slide\(slideNo).xml"))
            let aspect = max(0.01, page.imageAspectRatio.isFinite ? page.imageAspectRatio : 1)
            let pageW = min(width, height * aspect)
            let pageH = pageW / aspect
            let shapes = page.result.lines.enumerated().compactMap { lineIndex, line -> String? in
                let rect = line.boundingBox.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard !rect.isEmpty, !line.text.isEmpty else { return nil }
                let visualW = Double(rect.width) * pageW, visualH = Double(rect.height) * pageH
                let centerX = (width - pageW) / 2 + Double(rect.midX) * pageW
                let centerY = (height - pageH) / 2 + Double(1 - rect.midY) * pageH
                let swapped = line.direction?.swapsDimensions == true
                let w = swapped ? visualH : visualW, h = swapped ? visualW : visualH
                let rotation = (line.direction?.rawValue ?? 0) * 5_400_000
                let size = min(40_000, max(100, Int(h / 127.0 * 0.8)))
                return """
                <p:sp><p:nvSpPr><p:cNvPr id="\(lineIndex + 2)" name="文字 \(lineIndex + 1)"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm rot="\(rotation)"><a:off x="\(Int(centerX - w / 2))" y="\(Int(centerY - h / 2))"/><a:ext cx="\(max(1,Int(w)))" cy="\(max(1,Int(h)))"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/></p:spPr><p:txBody><a:bodyPr wrap="none" lIns="0" rIns="0" tIns="0" bIns="0"><a:normAutofit/></a:bodyPr><a:lstStyle/><a:p><a:r><a:rPr lang="zh-CN" sz="\(size)"><a:solidFill><a:srgbClr val="181818"/></a:solidFill><a:latin typeface="Calibri"/><a:ea typeface="Microsoft YaHei"/></a:rPr><a:t>\(escape(line.text))</a:t></a:r></a:p></p:txBody></p:sp>
                """
            }.joined()
            let slide = "<p:sld \(slideNS)><p:cSld><p:spTree>\(group)\(shapes)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
            parts.append(("ppt/slides/slide\(slideNo).xml", "presentationml.slide", slide))
            links.append(("ppt/slides/_rels/slide\(slideNo).xml.rels", rels([("slideLayout", "../slideLayouts/slideLayout1.xml")])))
        }
        let xml = "<p:presentation \(slideNS)><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx=\"\(Int(width))\" cy=\"\(Int(height))\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>"
        parts.append(("ppt/presentation.xml", "presentationml.presentation.main", xml))
        links.append(("ppt/_rels/presentation.xml.rels", rels(pr)))
        return try package("ppt/presentation.xml", parts: parts, links: links, compress: compress)
    }

    private static var officeTheme: String {
        let palette = [("dk1","111111"),("lt1","FFFFFF"),("dk2","323C4B"),("lt2","EEEEEE"),("accent1","304C76"),("accent2","885740"),("accent3","5B7759"),("accent4","776485"),("accent5","477B83"),("accent6","A77945"),("hlink","0049A4"),("folHlink","71308F")]
        let colors = palette.map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
        let fonts = "<a:latin typeface=\"Calibri\"/><a:ea typeface=\"Microsoft YaHei\"/><a:cs typeface=\"Arial\"/>"
        let fill = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let lines = [6350, 12700, 19050].map { "<a:ln w=\"\($0)\">\(fill)<a:prstDash val=\"solid\"/></a:ln>" }.joined()
        let fills = String(repeating: fill, count: 3)
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        return "<a:theme xmlns:a=\"\(drawing)\" name=\"Paperfolio\"><a:themeElements><a:clrScheme name=\"Paperfolio\">\(colors)</a:clrScheme><a:fontScheme name=\"Paperfolio\"><a:majorFont>\(fonts)</a:majorFont><a:minorFont>\(fonts)</a:minorFont></a:fontScheme><a:fmtScheme name=\"Paperfolio\"><a:fillStyleLst>\(fills)</a:fillStyleLst><a:lnStyleLst>\(lines)</a:lnStyleLst><a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>"
    }
}
