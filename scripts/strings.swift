// Keeps the string catalogs in step with the code. Needs the string data of a debug build.
//
// swift scripts/strings.swift sync <DerivedData>   adds new texts to the catalogs and removes unused ones
// swift scripts/strings.swift check <DerivedData>  fails if a catalog does not match the code, if a translation is
//                                                  missing or has other placeholders, or if code is not in English

import Foundation

/// The languages besides English, from scripts/languages.py, which the release scripts read as well.
let languages: [String] = {
    guard let text = try? String(contentsOfFile: "scripts/languages.py", encoding: .utf8),
        let list = text.firstMatch(of: #/LANGUAGES = \[(.*)\]/#)?.1
    else { fail("scripts/languages.py does not name the languages.") }
    return list.matches(of: #/"([^"]+)"/#).map { String($0.1) }
}()
let catalogs = [
    (target: "Diskeed", path: "Diskeed/Resources/Localizable.xcstrings"),
    (target: "DiskeedFinderExtension", path: "FinderExtension/Localizable.xcstrings"),
    (target: "DiskeedCore", path: "Packages/DiskeedKit/Sources/DiskeedCore/Resources/Localizable.xcstrings"),
]
/// The texts of these catalogs come from project.yml instead of the code.
let otherCatalogs = ["Diskeed/Resources/InfoPlist.xcstrings"]
let englishOnly = [
    "Diskeed", "FinderExtension", "cli", "scripts", "Config", "docs", "Packages/DiskeedKit/Package.swift", "Packages/DiskeedKit/Sources",
    "Packages/DiskeedKit/Tests", "Makefile", "project.yml", "README.md", "CONTRIBUTING.md",
]

struct Catalog: Decodable {
    struct Entry: Decodable {
        var extractionState: String?
        var shouldTranslate: Bool?
        var localizations: [String: Localization]?
    }
    struct Localization: Decodable { var stringUnit: Unit? }
    struct Unit: Decodable { var state: String; var value: String }
    var strings: [String: Entry]

    init(_ url: URL) throws { self = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url)) }
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

/// Catalogs hold the translations, and the local signing settings are not part of the repository.
func isCode(_ url: URL) -> Bool {
    // Release notes are translated: docs/release-notes/<version>/<language>.md.
    let isTranslatedNote = url.path.contains("/docs/release-notes/") && url.lastPathComponent != "en.md"
    return !["xcstrings", "icns"].contains(url.pathExtension) && !url.lastPathComponent.hasSuffix(".local.xcconfig") && !isTranslatedNote
}

func files(in path: String) -> [URL] {
    let url = URL(fileURLWithPath: path)
    guard let all = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) else { return [] }
    let found = all.compactMap { $0 as? URL }
    return found.isEmpty ? [url] : found
}

/// The string data that the compiler wrote for a target. Xcode adds "-t" to the targets of packages.
func stringData(of target: String, in derivedData: String) -> [String] {
    let folders = ["\(target).build", "\(target)-t.build"]
    let found = files(in: derivedData + "/Build/Intermediates.noindex").filter {
        $0.pathExtension == "stringsdata" && $0.pathComponents.suffix(4).first.map(folders.contains) == true
    }
    if found.isEmpty { fail("There is no string data of \(target). Run make build first.") }
    return found.map(\.path)
}

func sync(_ catalog: URL, with data: [String]) throws {
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    tool.arguments = ["xcstringstool", "sync", catalog.path, "--stringsdata"] + data
    try tool.run()
    tool.waitUntilExit()
    if tool.terminationStatus != 0 { fail("xcstringstool could not update \(catalog.path).") }
}

/// The placeholders of a text with their positions, such as ["1@", "2lld"].
func placeholders(_ text: String) -> [String] {
    var next = 0
    return text.matches(of: #/%(?:(\d+)\$)?(lld|@|d|f)/#).map { match in
        next += 1
        return "\(match.1.map(String.init) ?? String(next))\(match.2)"
    }.sorted()
}

func translationProblems(_ catalog: Catalog) -> [String] {
    catalog.strings.sorted { $0.key < $1.key }.flatMap { key, entry -> [String] in
        if entry.extractionState == "stale" { return ["“\(key)” is not used any more"] }
        if entry.shouldTranslate == false { return [] }
        return languages.compactMap { language in
            guard let unit = entry.localizations?[language]?.stringUnit, unit.state == "translated" else {
                return "“\(key)” has no \(language) translation"
            }
            return placeholders(unit.value) == placeholders(key) ? nil : "“\(key)” has other placeholders in \(language)"
        }
    }
}

func check(_ derivedData: String) throws {
    var problems: [String] = []
    let folder = FileManager.default.temporaryDirectory.appending(path: "diskeed-strings-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    for (target, path) in catalogs {
        // The name of the file is the name of the table, so the copy must keep it.
        let copy = folder.appending(path: target).appending(path: "Localizable.xcstrings")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
        try sync(copy, with: stringData(of: target, in: derivedData))
        let current = try Catalog(URL(fileURLWithPath: path)), updated = try Catalog(copy)
        problems += Set(current.strings.keys).subtracting(updated.strings.keys).sorted().map { "\(path): “\($0)” is not used any more" }
        problems += translationProblems(updated).map { "\(path): \($0)" }
    }
    for path in otherCatalogs { problems += translationProblems(try Catalog(URL(fileURLWithPath: path))).map { "\(path): \($0)" } }

    // The bundles must name the same languages, or macOS does not offer one of them.
    let bundles = "CFBundleLocalizations: [\((["en"] + languages).joined(separator: ", "))]"
    let project = (try? String(contentsOfFile: "project.yml", encoding: .utf8)) ?? ""
    if project.components(separatedBy: "CFBundleLocalizations:").count - 1 != project.components(separatedBy: bundles).count - 1 {
        problems.append("project.yml: every CFBundleLocalizations must be [\((["en"] + languages).joined(separator: ", "))]")
    }

    for url in englishOnly.flatMap(files) where isCode(url) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
        for (index, line) in text.components(separatedBy: "\n").enumerated()
        where line.unicodeScalars.contains(where: \.properties.isIdeographic) {
            problems.append("\(url.relativePath):\(index + 1): the text is not in English")
        }
    }
    if !problems.isEmpty { fail((["The texts need attention. make strings updates the catalogs."] + problems).joined(separator: "\n  ")) }
}

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 2, let command = arguments.first, let derivedData = arguments.last else {
    fail("Usage: swift scripts/strings.swift sync|check <DerivedData>")
}
switch command {
case "sync": for (target, path) in catalogs { try sync(URL(fileURLWithPath: path), with: stringData(of: target, in: derivedData)) }
case "check": try check(derivedData)
default: fail("Unknown command: \(command)")
}
