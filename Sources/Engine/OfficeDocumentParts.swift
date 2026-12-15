import Foundation

/// The smallest Office Open XML packages (ECMA-376) that the common office
/// suites, the system's own apps and Quick Look open without a repair
/// prompt. Every part a consumer requires is here; optional ones (docProps,
/// styles, settings) are left out and the apps fill in their defaults.
enum OfficeDocumentParts {
  private static let header = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
  private static let relationshipsNS =
    "http://schemas.openxmlformats.org/package/2006/relationships"
  private static let rNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  private static let relTypeBase =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
  private static let contentTypeBase = "application/vnd.openxmlformats-officedocument."

  static func part(_ path: String, _ xml: String) -> ZipWriter.Entry {
    ZipWriter.Entry(path: path, data: Data((header + xml).utf8))
  }

  /// [Content_Types].xml: the two defaults every package needs plus one override per part.
  static func contentTypes(_ overrides: [(part: String, type: String)]) -> ZipWriter.Entry {
    let items = overrides.map { override in
      #"<Override PartName="\#(override.part)" ContentType="\#(contentTypeBase)\#(override.type)"/>"#
    }.joined()
    return part(
      "[Content_Types].xml",
      """
      <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
      <Default Extension="xml" ContentType="application/xml"/>\(items)</Types>
      """)
  }

  /// A .rels part; each relationship is (id, type suffix, target).
  static func relationships(_ path: String, _ items: [(id: String, type: String, target: String)])
    -> ZipWriter.Entry
  {
    let body = items.map { item in
      #"<Relationship Id="\#(item.id)" Type="\#(relTypeBase)\#(item.type)" Target="\#(item.target)"/>"#
    }.joined()
    return part(path, #"<Relationships xmlns="\#(relationshipsNS)">\#(body)</Relationships>"#)
  }

  static func packageRoot(mainPart: String) -> ZipWriter.Entry {
    relationships("_rels/.rels", [("rId1", "officeDocument", mainPart)])
  }

  // MARK: Word processing (.docx)

  static var docx: [ZipWriter.Entry] {
    [
      contentTypes([("/word/document.xml", "wordprocessingml.document.main+xml")]),
      packageRoot(mainPart: "word/document.xml"),
      part(
        "word/document.xml",
        """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">\
        <w:body><w:p/></w:body></w:document>
        """),
    ]
  }

  // MARK: Spreadsheet (.xlsx)

  static var xlsx: [ZipWriter.Entry] {
    let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    return [
      contentTypes([
        ("/xl/workbook.xml", "spreadsheetml.sheet.main+xml"),
        ("/xl/worksheets/sheet1.xml", "spreadsheetml.worksheet+xml"),
      ]),
      packageRoot(mainPart: "xl/workbook.xml"),
      relationships("xl/_rels/workbook.xml.rels", [("rId1", "worksheet", "worksheets/sheet1.xml")]),
      // The sheet name is file content in the format's own convention ("Sheet1").
      part(
        "xl/workbook.xml",
        """
        <workbook xmlns="\(main)" xmlns:r="\(rNS)">\
        <sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
        """),
      part("xl/worksheets/sheet1.xml", #"<worksheet xmlns="\#(main)"><sheetData/></worksheet>"#),
    ]
  }

  // MARK: Presentation (.pptx)

  /// One blank slide on one master with one blank layout and a theme — the
  /// parts a presentation app refuses to open without. A deck with no slides at all is
  /// valid too, but Quick Look then renders nothing and never finishes.
  static var pptx: [ZipWriter.Entry] {
    [
      contentTypes([
        ("/ppt/presentation.xml", "presentationml.presentation.main+xml"),
        ("/ppt/slideMasters/slideMaster1.xml", "presentationml.slideMaster+xml"),
        ("/ppt/slideLayouts/slideLayout1.xml", "presentationml.slideLayout+xml"),
        ("/ppt/slides/slide1.xml", "presentationml.slide+xml"),
        ("/ppt/theme/theme1.xml", "theme+xml"),
        ("/ppt/presProps.xml", "presentationml.presProps+xml"),
        ("/ppt/tableStyles.xml", "presentationml.tableStyles+xml"),
      ]),
      packageRoot(mainPart: "ppt/presentation.xml"),
      relationships(
        "ppt/_rels/presentation.xml.rels",
        [
          ("rId1", "slideMaster", "slideMasters/slideMaster1.xml"),
          ("rId2", "theme", "theme/theme1.xml"),
          ("rId3", "presProps", "presProps.xml"),
          ("rId4", "tableStyles", "tableStyles.xml"),
          ("rId5", "slide", "slides/slide1.xml"),
        ]),
      part(
        "ppt/presentation.xml",
        """
        <p:presentation xmlns:a="\(PresentationXML.drawingNS)" xmlns:r="\(rNS)" xmlns:p="\(PresentationXML.presentationNS)">\
        <p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>\
        <p:sldIdLst><p:sldId id="256" r:id="rId5"/></p:sldIdLst>\
        <p:sldSz cx="12192000" cy="6858000"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """),
      relationships(
        "ppt/slideMasters/_rels/slideMaster1.xml.rels",
        [
          ("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml"),
          ("rId2", "theme", "../theme/theme1.xml"),
        ]),
      part("ppt/slideMasters/slideMaster1.xml", PresentationXML.slideMaster),
      relationships(
        "ppt/slideLayouts/_rels/slideLayout1.xml.rels",
        [
          ("rId1", "slideMaster", "../slideMasters/slideMaster1.xml")
        ]),
      part("ppt/slideLayouts/slideLayout1.xml", PresentationXML.blankLayout),
      relationships(
        "ppt/slides/_rels/slide1.xml.rels",
        [
          ("rId1", "slideLayout", "../slideLayouts/slideLayout1.xml")
        ]),
      part("ppt/slides/slide1.xml", PresentationXML.blankSlide),
      part("ppt/theme/theme1.xml", PresentationXML.theme),
      part(
        "ppt/presProps.xml", #"<p:presentationPr xmlns:p="\#(PresentationXML.presentationNS)"/>"#),
      part(
        "ppt/tableStyles.xml",
        #"<a:tblStyleLst xmlns:a="\#(PresentationXML.drawingNS)" def="\#(PresentationXML.defaultTableStyle)"/>"#
      ),
    ]
  }
}

/// The long PresentationML / DrawingML parts, kept apart so the package layout above reads at a glance.
enum PresentationXML {
  static let drawingNS = "http://schemas.openxmlformats.org/drawingml/2006/main"
  static let presentationNS = "http://schemas.openxmlformats.org/presentationml/2006/main"
  private static let rNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  /// "Medium Style 2 – Accent 1", the table style the format's reference theme declares as default.
  static let defaultTableStyle = "{5C22544A-7EE6-4342-B048-85BDC9FD1C3A}"

  private static let emptyShapeTree = """
    <p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>\
    <p:grpSpPr/></p:spTree></p:cSld>
    """

  static let slideMaster = """
    <p:sldMaster xmlns:a="\(drawingNS)" xmlns:r="\(rNS)" xmlns:p="\(presentationNS)">\(emptyShapeTree)\
    <p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" accent1="accent1" accent2="accent2" accent3="accent3" \
    accent4="accent4" accent5="accent5" accent6="accent6" hlink="hlink" folHlink="folHlink"/>\
    <p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst></p:sldMaster>
    """

  static let blankLayout = """
    <p:sldLayout xmlns:a="\(drawingNS)" xmlns:r="\(rNS)" xmlns:p="\(presentationNS)" type="blank" preserve="1">\
    \(emptyShapeTree.replacingOccurrences(of: "<p:cSld>", with: #"<p:cSld name="Blank">"#))\
    <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>
    """

  static let blankSlide = """
    <p:sld xmlns:a="\(drawingNS)" xmlns:r="\(rNS)" xmlns:p="\(presentationNS)">\(emptyShapeTree)\
    <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>
    """

  /// The format's reference palette and fonts; the format scheme lists the three
  /// entries per style list that the schema requires.
  static let theme = """
    <a:theme xmlns:a="\(drawingNS)" name="Theme"><a:themeElements>\
    <a:clrScheme name="Default">\
    <a:dk1><a:sysClr val="windowText" lastClr="000000"/></a:dk1><a:lt1><a:sysClr val="window" lastClr="FFFFFF"/></a:lt1>\
    <a:dk2><a:srgbClr val="44546A"/></a:dk2><a:lt2><a:srgbClr val="E7E6E6"/></a:lt2>\
    <a:accent1><a:srgbClr val="4472C4"/></a:accent1><a:accent2><a:srgbClr val="ED7D31"/></a:accent2>\
    <a:accent3><a:srgbClr val="A5A5A5"/></a:accent3><a:accent4><a:srgbClr val="FFC000"/></a:accent4>\
    <a:accent5><a:srgbClr val="5B9BD5"/></a:accent5><a:accent6><a:srgbClr val="70AD47"/></a:accent6>\
    <a:hlink><a:srgbClr val="0563C1"/></a:hlink><a:folHlink><a:srgbClr val="954F72"/></a:folHlink>\
    </a:clrScheme>\
    <a:fontScheme name="Default">\
    <a:majorFont><a:latin typeface="Calibri Light"/><a:ea typeface=""/><a:cs typeface=""/></a:majorFont>\
    <a:minorFont><a:latin typeface="Calibri"/><a:ea typeface=""/><a:cs typeface=""/></a:minorFont>\
    </a:fontScheme>\
    <a:fmtScheme name="Default">\
    <a:fillStyleLst>\(threeTimes("<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"))</a:fillStyleLst>\
    <a:lnStyleLst>\(threeTimes("<a:ln w=\"6350\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>"))</a:lnStyleLst>\
    <a:effectStyleLst>\(threeTimes("<a:effectStyle><a:effectLst/></a:effectStyle>"))</a:effectStyleLst>\
    <a:bgFillStyleLst>\(threeTimes("<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"))</a:bgFillStyleLst>\
    </a:fmtScheme></a:themeElements></a:theme>
    """

  private static func threeTimes(_ xml: String) -> String { String(repeating: xml, count: 3) }
}
