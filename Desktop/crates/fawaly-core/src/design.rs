//! What counts as interface work, judged from the files it touches. A model may call a
//! task anything, so the design advisor's part is decided by what really changes.

use std::io::Read;
use std::path::Path;

/// Files that only describe how something looks or is laid out.
const ALWAYS: [&str; 24] = [
    "css", "scss", "sass", "less", "styl", "pcss", "html", "htm", "vue", "svelte", "astro", "jsx", "tsx", "xib", "storyboard", "xaml", "axaml", "qml", "blade", "hbs", "ejs", "njk",
    "liquid", "erb",
];

/// Source files that hold interfaces and other code alike, with what gives an interface away.
fn marks(kind: &str) -> &'static [&'static str] {
    match kind {
        "swift" => &["import SwiftUI", "import UIKit", "import AppKit", "some View"],
        "kt" => &["@Composable", "setContentView"],
        "java" => &["setContentView", "javax.swing", "javafx."],
        "dart" => &["Widget build(", "package:flutter/material", "package:flutter/cupertino"],
        "js" => &["className", "innerHTML", "createElement(", "styled."],
        "ts" => &["className", "innerHTML", "createElement(", "styled.", "templateUrl"],
        "php" => &["<div", "<html", "<form", "<section"],
        "py" => &["tkinter", "PyQt", "PySide", "streamlit"],
        "cs" => &["System.Windows.Forms", "System.Windows.Controls", "Avalonia.Controls"],
        _ => &[],
    }
}

pub fn is_interface(file: &Path, content: &str) -> bool {
    let kind = file.extension().map(|kind| kind.to_string_lossy().to_lowercase()).unwrap_or_default();
    if ALWAYS.contains(&kind.as_str()) {
        return true;
    }
    if kind == "xml" {
        return file.to_string_lossy().replace('\\', "/").contains("/res/layout");
    }
    let marks = marks(&kind);
    let name = file.file_stem().map(|name| name.to_string_lossy().to_lowercase()).unwrap_or_default();
    // A test or a build setting that names an interface is not one.
    if marks.is_empty() || ["test", "tests", ".spec", ".config"].iter().any(|end| name.ends_with(end)) {
        return false;
    }
    let mut head = Vec::new();
    if let Ok(file) = std::fs::File::open(file) {
        let _ = file.take(65_536).read_to_end(&mut head);
    }
    let head = String::from_utf8_lossy(&head);
    marks.iter().any(|mark| content.contains(mark) || head.contains(mark))
}

pub fn interface_files(changed: &[String], project: &Path) -> Vec<String> {
    changed.iter().filter(|path| is_interface(&project.join(path), "")).cloned().collect()
}

/// Goes before the primary's brief, so the design advisor works as one whatever the brief leaves out.
pub const BRIEF: &str = "You are the team's UI/UX design advisor, and the reference for everything the user sees and touches. Cover layout, spacing, hierarchy, colours, type, components and their states (empty, loading, error, disabled), responsive behaviour, accessibility (contrast, focus, labels, target size), right-to-left languages where the product has them, and consistency with the design the project already has. If you may edit the project, build the interface part yourself and leave unrelated logic alone. If not, answer with decisions precise enough to build from: exact values, component structure and states. End with a short list of what to check on screen.\n\nTask from the primary:\n\n";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_interface_is_told_by_its_file_and_its_content() {
        for (path, content, expected) in [
            ("a/site.css", "", true),
            ("app/res/layout/main.xml", "", true),
            ("pom.xml", "", false),
            ("ui.js", "x.innerHTML = 1", true),
            ("server.js", "listen()", false),
            ("ui.test.js", "innerHTML", false),
            ("main.rs", "innerHTML", false),
        ] {
            assert_eq!(is_interface(&Path::new("/p").join(path), content), expected, "{path}");
        }
    }
}
