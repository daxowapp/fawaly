//! What a task changed in one file, line by line.

use serde::Serialize;
use std::path::Path;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Same,
    Added,
    Removed,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Line {
    pub kind: Kind,
    /// Its number in the file before and after. None where the line is not there.
    pub old: Option<usize>,
    pub new: Option<usize>,
    pub text: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case", tag = "kind", content = "hunks")]
pub enum Content {
    /// Runs of lines with a few unchanged ones around each change.
    Text(Vec<Vec<Line>>),
    /// Not text, too long to compare, or without a copy.
    Binary,
    Long,
    Missing,
    /// Only its permissions are different.
    Unchanged,
}

const LONGEST: u64 = 2_000_000;
const MOST_LINES: usize = 20_000;
const MOST_CHANGES: usize = 4_000;
const CONTEXT: usize = 3;

enum Side {
    Nothing,
    Bytes(Vec<u8>),
    Long,
    Missing,
}

fn read(file: Option<&Path>) -> Side {
    let Some(file) = file else { return Side::Nothing };
    if let Ok(target) = std::fs::read_link(file) {
        return Side::Bytes(format!("→ {}", target.display()).into_bytes());
    }
    match std::fs::metadata(file) {
        Ok(info) if info.len() > LONGEST => Side::Long,
        Ok(_) => std::fs::read(file).map_or(Side::Missing, Side::Bytes),
        Err(_) => Side::Missing,
    }
}

/// None stands for a side where the file does not exist.
pub fn compare(before: Option<&Path>, after: Option<&Path>) -> Content {
    let text = |side: Side| match side {
        Side::Nothing => Ok(None),
        Side::Bytes(bytes) => Ok(Some(bytes)),
        Side::Long => Err(Content::Long),
        Side::Missing => Err(Content::Missing),
    };
    let (old, new) = match (text(read(before)), text(read(after))) {
        (Ok(old), Ok(new)) => (old, new),
        (Err(why), _) | (_, Err(why)) => return why,
    };
    if old == new {
        return Content::Unchanged;
    }
    let decode = |bytes: Option<Vec<u8>>| String::from_utf8(bytes.unwrap_or_default()).ok().filter(|text| !text.contains('\0'));
    match (decode(old), decode(new)) {
        (Some(old), Some(new)) => compare_lines(&old.lines().collect::<Vec<_>>(), &new.lines().collect::<Vec<_>>()),
        _ => Content::Binary,
    }
}

/// Which lines of each side have no partner on the other, by Myers' algorithm.
fn differences(old: &[&str], new: &[&str]) -> (Vec<bool>, Vec<bool>) {
    let (count, other) = (old.len(), new.len());
    let mut removed = vec![true; count];
    let mut added = vec![true; other];
    let most = count + other;
    let middle = most as isize;
    let mut furthest = vec![0_usize; 2 * most + 3];
    let at = |diagonal: isize| (diagonal + middle + 1) as usize;
    let mut history = Vec::new();
    'search: for depth in 0..=most as isize {
        // Only the diagonals this step can reach are kept, or long files would need gigabytes.
        history.push(furthest[at(-depth - 1).min(furthest.len() - 1)..=at(depth + 1).min(furthest.len() - 1)].to_vec());
        let mut diagonal = -depth;
        while diagonal <= depth {
            let down = diagonal == -depth || (diagonal != depth && furthest[at(diagonal - 1)] < furthest[at(diagonal + 1)]);
            let mut x = if down { furthest[at(diagonal + 1)] } else { furthest[at(diagonal - 1)] + 1 };
            let mut y = (x as isize - diagonal) as usize;
            while x < count && y < other && old[x] == new[y] {
                x += 1;
                y += 1;
            }
            furthest[at(diagonal)] = x;
            if x >= count && y >= other {
                break 'search;
            }
            diagonal += 2;
        }
    }
    let (mut x, mut y) = (count, other);
    for depth in (0..history.len() as isize).rev() {
        let row = &history[depth as usize];
        let value = |diagonal: isize| row[(diagonal + depth + 1) as usize];
        let diagonal = x as isize - y as isize;
        let down = diagonal == -depth || (diagonal != depth && value(diagonal - 1) < value(diagonal + 1));
        let before = if down { diagonal + 1 } else { diagonal - 1 };
        let start = if depth == 0 { 0 } else { value(before) };
        let start_y = if depth == 0 { 0 } else { (start as isize - before) as usize };
        while x > start && y > start_y {
            x -= 1;
            y -= 1;
            removed[x] = false;
            added[y] = false;
        }
        (x, y) = (start, start_y);
    }
    (removed, added)
}

pub fn compare_lines(old: &[&str], new: &[&str]) -> Content {
    if old.len() > MOST_LINES || new.len() > MOST_LINES {
        return Content::Long;
    }
    // What is the same at both ends is most of a file, and need not be compared.
    let start = old.iter().zip(new).take_while(|(one, two)| one == two).count();
    let end = old[start..].iter().rev().zip(new[start..].iter().rev()).take_while(|(one, two)| one == two).count();
    let one = &old[start..old.len() - end];
    let two = &new[start..new.len() - end];
    let (removed, added) = if one.len() + two.len() <= MOST_CHANGES { differences(one, two) } else { (vec![true; one.len()], vec![true; two.len()]) };
    let mut all: Vec<Line> = Vec::new();
    let same = |from: usize, to: usize| Line { kind: Kind::Same, old: Some(from + 1), new: Some(to + 1), text: old[from].to_string() };
    all.extend((start.saturating_sub(CONTEXT)..start).map(|index| same(index, index)));
    let (mut left, mut right) = (0, 0);
    while left < one.len() || right < two.len() {
        if left < one.len() && removed[left] {
            all.push(Line { kind: Kind::Removed, old: Some(start + left + 1), new: None, text: one[left].to_string() });
            left += 1;
        } else if right < two.len() && added[right] {
            all.push(Line { kind: Kind::Added, old: None, new: Some(start + right + 1), text: two[right].to_string() });
            right += 1;
        } else {
            all.push(same(start + left, start + right));
            left += 1;
            right += 1;
        }
    }
    all.extend((0..end.min(CONTEXT)).map(|step| same(old.len() - end + step, new.len() - end + step)));
    let changes: Vec<usize> = (0..all.len()).filter(|index| all[*index].kind != Kind::Same).collect();
    let Some(first) = changes.first() else { return Content::Unchanged };
    let mut hunks = Vec::new();
    let mut from = first.saturating_sub(CONTEXT);
    let mut last = *first;
    for index in &changes[1..] {
        if index - last > CONTEXT * 2 {
            hunks.push(all[from..=last + CONTEXT].to_vec());
            from = index - CONTEXT;
        }
        last = *index;
    }
    hunks.push(all[from..=(last + CONTEXT).min(all.len() - 1)].to_vec());
    Content::Text(hunks)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown(old: &str, new: &str) -> Vec<String> {
        let Content::Text(hunks) = compare_lines(&old.lines().collect::<Vec<_>>(), &new.lines().collect::<Vec<_>>()) else { panic!("no text") };
        let sign = |kind| match kind {
            Kind::Same => ' ',
            Kind::Added => '+',
            Kind::Removed => '-',
        };
        hunks.iter().map(|hunk| hunk.iter().map(|line| format!("{}{}", sign(line.kind), line.text)).collect::<Vec<_>>().join("|")).collect()
    }

    #[test]
    fn changes_come_with_the_lines_around_them() {
        assert_eq!(shown("a\nb\nc\nd\ne", "a\nb\nX\nd\ne"), [" a| b|-c|+X| d| e"]);
        assert_eq!(shown("a\nb\nc", "b\nc\nd"), ["-a| b| c|+d"]);
        assert_eq!(shown("", "one\ntwo"), ["+one|+two"]);
        let long: Vec<String> = (0..40).map(|line| line.to_string()).collect();
        let mut other = long.clone();
        other[5] = "x".into();
        other[30] = "y".into();
        let hunks = shown(&long.join("\n"), &other.join("\n"));
        assert_eq!(hunks, [" 2| 3| 4|-5|+x| 6| 7| 8", " 27| 28| 29|-30|+y| 31| 32| 33"]);
    }

    #[test]
    fn both_sides_can_be_rebuilt_from_any_comparison() {
        // A small fixed generator, so that a failure can be repeated.
        let mut seed = 7_u64;
        let mut next = |most: u64| {
            seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
            (seed >> 33) % most
        };
        for _ in 0..400 {
            let side = |next: &mut dyn FnMut(u64) -> u64| (0..next(14)).map(|_| ["a", "b", "c", "d"][next(4) as usize]).collect::<Vec<_>>();
            let (old, new) = (side(&mut next), side(&mut next));
            let (removed, added) = differences(&old, &new);
            let left: Vec<_> = old.iter().zip(&removed).filter(|(_, gone)| !**gone).map(|(line, _)| line).collect();
            let right: Vec<_> = new.iter().zip(&added).filter(|(_, fresh)| !**fresh).map(|(line, _)| line).collect();
            assert_eq!(left, right, "{old:?} {new:?}");
        }
    }

    #[test]
    fn what_cannot_be_shown_says_why() {
        let folder = tempfile::tempdir().unwrap();
        let file = |name: &str, bytes: &[u8]| {
            let path = folder.path().join(name);
            std::fs::write(&path, bytes).unwrap();
            path
        };
        let text = file("text", b"a\n");
        assert_eq!(compare(Some(&text), Some(&file("same", b"a\n"))), Content::Unchanged);
        assert_eq!(compare(Some(&text), Some(&file("bytes", b"a\0b"))), Content::Binary);
        assert_eq!(compare(Some(&text), Some(&file("long", &vec![b'a'; LONGEST as usize + 1]))), Content::Long);
        assert_eq!(compare(Some(&text), Some(&folder.path().join("gone"))), Content::Missing);
        assert!(matches!(compare(None, Some(&text)), Content::Text(_)));
    }
}
