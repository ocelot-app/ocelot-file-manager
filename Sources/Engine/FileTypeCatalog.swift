import Foundation
import UniformTypeIdentifiers

/// What a file-type icon shows: a category (colour and glyph), a
/// short label from the extension, and for source files the language's logo.
public enum FileTypeCategory: String, CaseIterable, Sendable {
  case image, rawPhoto, vector, video, audio, pdf, plainText, markdown, richText
  case wordProcessing, spreadsheet, presentation, ebook, archive, diskImage, installer
  case font, model3D, database, code, web, data, log, certificate, email, calendar
  case contact, torrent, executable, unknown

  /// Mixed mode (the default) draws a type icon for these: files whose system
  /// icon is a blank page or an editor's generic one. Documents, media and
  /// archives keep the icon their app provides.
  public var replacedInMixed: Bool {
    switch self {
    case .code, .web, .data, .log, .certificate, .executable, .plainText, .markdown, .unknown:
      return true
    default: return false
    }
  }
}

public struct FileTypeInfo: Hashable, Sendable {
  public let category: FileTypeCategory
  /// The extension in capitals, at most `FileTypeCatalog.maxLabelLength` characters.
  public let label: String
  /// Asset name of the language logo (`lang-…`), nil when the glyph is the category's.
  public let logo: String?
}

public enum FileTypeCatalog {
  /// "SWIFT" fits, "MARKDOWN" becomes "MARKD": the label must stay readable at 16 pt.
  public static let maxLabelLength = 5

  /// Logos withdrawn from the shipped set, by asset name without "lang-"
  /// ("java", "docker"). A trademark owner may ask for a logo to go: naming it
  /// here honours the request in one release, and the file keeps its category
  /// glyph.
  public static let deniedLogos: Set<String> = []

  /// The type a file is shown as. The content type decides (a camera's
  /// `.mts` is a video, whatever a table says); the extension table only
  /// fills in where the system knows no more than "text" or nothing at all,
  /// and adds the logo when it agrees with the result. An ambiguous `.ts` is
  /// told apart by its content when the folder is listed
  /// (`ContentSniffer`), so a TypeScript file arrives here as source code.
  /// A logo named in `denied` is left out.
  public static func info(
    fileExtension: String, contentType: String?, denied: Set<String> = deniedLogos
  ) -> FileTypeInfo {
    let ext = fileExtension.lowercased()
    let label = String(ext.uppercased().prefix(maxLabelLength))
    let type =
      contentType.flatMap(UTType.init) ?? (ext.isEmpty ? nil : UTType(filenameExtension: ext))
    let entry = byExtension[ext]
    let category = resolvedCategory(system: type.map(category(of:)), table: entry?.category)
    let logo = entry.flatMap { entry -> String? in
      guard entry.category == category, let logo = entry.logo, !denied.contains(logo) else {
        return nil
      }
      return "lang-\(logo)"
    }
    return FileTypeInfo(category: category, label: label, logo: logo)
  }

  /// The system's category wins unless it is only "text" or unknown.
  static func resolvedCategory(system: FileTypeCategory?, table: FileTypeCategory?)
    -> FileTypeCategory
  {
    guard let system else { return table ?? .unknown }
    guard let table, system == .unknown || system == .plainText else { return system }
    return table
  }

  /// Broad categories by conformance, most specific first.
  static func category(of type: UTType) -> FileTypeCategory {
    let checks: [(UTType, FileTypeCategory)] = [
      (.pdf, .pdf), (.rawImage, .rawPhoto), (.svg, .vector), (.image, .image),
      (.movie, .video), (.video, .video), (.audio, .audio),
      (.rtf, .richText), (.rtfd, .richText), (.html, .web),
      (.sourceCode, .code), (.script, .code), (.shellScript, .code),
      (.json, .data), (.xml, .data), (.yaml, .data), (.propertyList, .data),
      (.log, .log), (.font, .font), (.threeDContent, .model3D), (.database, .database),
      (.emailMessage, .email), (.calendarEvent, .calendar), (.vCard, .contact),
      (.diskImage, .diskImage), (.archive, .archive), (.unixExecutable, .executable),
      (.spreadsheet, .spreadsheet), (.presentation, .presentation),
      (.epub, .ebook), (.text, .plainText),
    ]
    return checks.first { check in type.conforms(to: check.0) }?.1 ?? .unknown
  }

  /// Extension → category and logo (the asset name without "lang-").
  static let byExtension: [String: (category: FileTypeCategory, logo: String?)] = {
    var table: [String: (category: FileTypeCategory, logo: String?)] = [:]
    func add(_ category: FileTypeCategory, _ logo: String?, _ extensions: [String]) {
      for ext in extensions { table[ext] = (category, logo) }
    }
    // Languages with a logo.
    add(.code, "python", ["py", "pyw", "pyi"])
    add(.code, "javascript", ["js", "mjs", "cjs"])
    add(.code, "typescript", ["ts", "mts", "cts"])
    add(.code, "react", ["jsx"])
    add(.code, "react_ts", ["tsx"])
    add(.code, "rust", ["rs"])
    add(.code, "go", ["go"])
    add(.code, "java", ["java"])
    add(.code, "kotlin", ["kt", "kts"])
    add(.code, "ruby", ["rb", "gemspec"])
    add(.code, "php", ["php"])
    add(.code, "c", ["c"])
    add(.code, "cpp", ["cpp", "cc", "cxx", "c++"])
    add(.code, "h", ["h"])
    add(.code, "hpp", ["hpp", "hh", "hxx"])
    add(.code, "csharp", ["cs"])
    add(.code, "objective-c", ["m"])
    add(.code, "objective-cpp", ["mm"])
    add(.code, "console", ["sh", "bash", "zsh", "fish", "command"])
    add(.code, "powershell", ["ps1", "psm1"])
    add(.code, "lua", ["lua"])
    add(.code, "dart", ["dart"])
    add(.code, "scala", ["scala", "sc"])
    add(.code, "haskell", ["hs"])
    add(.code, "elixir", ["ex", "exs"])
    add(.code, "erlang", ["erl", "hrl"])
    add(.code, "r", ["r"])
    add(.code, "julia", ["jl"])
    add(.code, "perl", ["pl", "pm"])
    add(.code, "database", ["sql"])
    add(.code, "vue", ["vue"])
    add(.code, "svelte", ["svelte"])
    add(.code, "zig", ["zig"])
    add(.code, "nim", ["nim"])
    add(.code, "ocaml", ["ml", "mli"])
    add(.code, "clojure", ["clj", "cljs", "edn"])
    add(.code, "groovy", ["groovy"])
    add(.code, "gradle", ["gradle"])
    add(.code, "graphql", ["graphql", "gql"])
    add(.code, "terraform", ["tf", "tfvars"])
    add(.code, "nix", ["nix"])
    add(.code, "cmake", ["cmake"])
    add(.code, "tex", ["tex", "sty", "cls"])
    add(.code, "fortran", ["f", "f90", "f95"])
    add(.code, "assembly", ["asm", "s"])
    add(.code, "elm", ["elm"])
    add(.code, "fsharp", ["fs", "fsx"])
    add(.code, "vim", ["vim"])
    add(.code, "proto", ["proto"])
    add(.code, "solidity", ["sol"])
    add(.code, "crystal", ["cr"])
    add(.code, "d", ["d"])
    add(.code, "gleam", ["gleam"])
    add(.code, "prisma", ["prisma"])
    add(.code, "astro", ["astro"])
    add(.code, "jupyter", ["ipynb"])
    add(.code, "webassembly", ["wasm", "wat"])
    add(.code, "arduino", ["ino"])
    add(.code, "verilog", ["v", "sv"])
    add(.code, "haxe", ["hx"])
    add(.code, "lisp", ["lisp", "el"])
    add(.code, "scheme", ["scm", "ss"])
    add(.code, "racket", ["rkt"])
    add(.code, "prolog", ["pro"])
    add(.code, "tcl", ["tcl"])
    add(.code, "mermaid", ["mmd", "mermaid"])
    add(.code, "hcl", ["hcl"])
    add(.code, "jinja", ["jinja", "j2"])
    add(.code, "mojo", ["mojo"])
    add(.code, "odin", ["odin"])
    add(.code, "purescript", ["purs"])
    add(.code, "reason", ["re", "rei"])
    add(.code, "rescript", ["res", "resi"])
    add(.code, "hack", ["hack"])
    add(.code, "godot", ["gd"])
    add(.code, "coffee", ["coffee"])
    add(.code, "pascal", ["pas"])
    add(.code, "ada", ["ada", "adb", "ads"])
    add(.code, "cobol", ["cob", "cbl"])
    add(.code, "http", ["http", "rest"])
    add(.code, "handlebars", ["hbs", "handlebars"])
    add(.code, "pug", ["pug"])
    add(.code, "ejs", ["ejs"])
    add(.code, "twig", ["twig"])
    add(.code, "liquid", ["liquid"])
    add(.code, "razor", ["cshtml", "razor"])
    add(.web, "html", ["html", "htm", "xhtml"])
    add(.web, "css", ["css"])
    add(.web, "sass", ["scss", "sass"])
    add(.web, "less", ["less"])
    add(.data, "json", ["json", "jsonc", "json5"])
    add(.data, "yaml", ["yaml", "yml"])
    add(.data, "toml", ["toml"])
    add(.data, "xml", ["xml", "xsd", "xsl"])
    add(.data, "editorconfig", ["editorconfig"])
    add(.markdown, "markdown", ["md", "markdown", "mdx"])
    // Categories without a logo.
    add(.data, nil, ["plist", "ini", "cfg", "conf", "env", "properties", "csv", "tsv", "lock"])
    add(.log, nil, ["log"])
    // ".key" is both a private key and a Keynote file: left to the content type.
    add(.certificate, nil, ["pem", "cer", "crt", "der", "p12", "pfx", "pub", "csr"])
    add(.plainText, nil, ["txt", "text"])
    add(.rawPhoto, nil, ["cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2"])
    add(.vector, nil, ["svg", "ai", "eps"])
    add(.wordProcessing, nil, ["doc", "docx", "odt", "pages"])
    add(.spreadsheet, nil, ["xls", "xlsx", "ods", "numbers"])
    add(.presentation, nil, ["ppt", "pptx", "odp"])
    add(.ebook, nil, ["epub", "mobi", "azw3", "fb2"])
    add(.diskImage, nil, ["dmg", "iso", "img"])
    add(.installer, nil, ["pkg", "mpkg"])
    add(.model3D, nil, ["obj", "stl", "usdz", "fbx", "gltf", "glb", "blend"])
    add(.database, nil, ["sqlite", "sqlite3", "db"])
    add(.email, nil, ["eml", "emlx", "msg"])
    add(.calendar, nil, ["ics"])
    add(.contact, nil, ["vcf"])
    add(.torrent, nil, ["torrent"])
    return table
  }()
}
