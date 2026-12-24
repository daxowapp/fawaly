import Foundation

/// What counts as interface work, judged from the files it touches. A model may call a
/// task anything, so the design advisor's part is decided by what really changes.
enum DesignWork {
    /// Files that only describe how something looks or is laid out.
    private static let always: Set<String> = ["css", "scss", "sass", "less", "styl", "pcss", "html", "htm", "vue", "svelte", "astro", "jsx", "tsx",
                                              "xib", "storyboard", "xaml", "axaml", "qml", "blade", "hbs", "ejs", "njk", "liquid", "erb"]
    /// Source files that hold interfaces and other code alike, with what gives an interface away.
    private static let marks: [String: [String]] = [
        "swift": ["import SwiftUI", "import UIKit", "import AppKit", "some View"],
        "kt": ["@Composable", "setContentView"], "java": ["setContentView", "javax.swing", "javafx."],
        "dart": ["Widget build(", "package:flutter/material", "package:flutter/cupertino"],
        "js": ["className", "innerHTML", "createElement(", "styled."], "ts": ["className", "innerHTML", "createElement(", "styled.", "templateUrl"],
        "php": ["<div", "<html", "<form", "<section"], "py": ["tkinter", "PyQt", "PySide", "streamlit"]
    ]
    private static let readLimit = 65_536

    static func isInterface(_ path: String, content: String = "") -> Bool {
        let file = URL(fileURLWithPath: path), kind = file.pathExtension.lowercased()
        if always.contains(kind) { return true }
        if kind == "xml" { return path.contains("/res/layout") }
        guard let marks = marks[kind] else { return false }
        // A test or a build setting that names an interface is not one.
        let name = file.deletingPathExtension().lastPathComponent.lowercased()
        if name.hasSuffix("test") || name.hasSuffix("tests") || name.hasSuffix(".test") || name.hasSuffix(".spec") || name.hasSuffix(".config") { return false }
        return marks.contains(where: content.contains) || marks.contains(where: head(file).contains)
    }

    static func interfaceFiles(_ changed: [String], in project: URL) -> [String] {
        changed.filter { isInterface(project.appendingPathComponent($0).path) }
    }

    private static func head(_ file: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        return String(decoding: (try? handle.read(upToCount: readLimit)) ?? Data(), as: UTF8.self)
    }

    /// Goes before the primary's brief, so the design advisor works as one whatever the brief leaves out.
    static let brief = """
    You are the team's UI/UX design advisor, and the reference for everything the user sees and touches. Cover layout, spacing, hierarchy, colours, type, components and their states (empty, loading, error, disabled), responsive behaviour, accessibility (contrast, focus, labels, target size), right-to-left languages where the product has them, and consistency with the design the project already has. If you may edit the project, build the interface part yourself and leave unrelated logic alone. If not, answer with decisions precise enough to build from: exact values, component structure and states. End with a short list of what to check on screen.

    Task from the primary:

    """
}
