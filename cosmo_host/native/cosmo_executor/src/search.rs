// Origin: wanda

//! The search request: a regular expression in the lines of the text files under a path.

use std::borrow::Cow;
use std::io::{self, Read};
use std::os::fd::{AsFd, AsRawFd, OwnedFd};

use regex::bytes::{Regex, RegexBuilder};
use serde::de::IgnoredAny;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::cancel::Cancel;
use crate::fs::{
    classify, clean_path, decode, fail, kind, names, regular, stopped, Failure, MAX_DEPTH,
    READ_FLAGS,
};
use crate::server::Server;
use crate::sys;

const MAX_PATTERN: usize = 4096;
const DEFAULT_MATCHES: i64 = 100;
const MAX_MATCHES: i64 = 1000;
/// The longest line that is given back, and the most text of all the lines together.
const MAX_MATCH_LINE: usize = 2000;
const MAX_MATCH_TEXT: usize = 256 << 10;
/// What one search reads at most: the size of a file, the number of files and their bytes.
const MAX_SEARCH_FILE: u64 = 8 << 20;
const MAX_SEARCH_FILES: usize = 20000;
const MAX_SEARCH_BYTES: u64 = 256 << 20;
/// A file with a null byte this early is not text.
const SNIFF_BYTES: u64 = 8000;
/// The most files and directories that one search passes, whether or not it reads them.
pub(crate) const MAX_SEARCH_ENTRIES: usize = 200_000;

#[derive(Serialize)]
struct Match {
    line: usize,
    text: String,
    /// The text is not all of the line, or not byte for byte.
    cut: bool,
}

#[derive(Serialize)]
struct FileMatches {
    path: String,
    hash: String,
    total_lines: usize,
    matches: Vec<Match>,
}

#[derive(Serialize, Default)]
pub(crate) struct SearchResult {
    files: Vec<FileMatches>,
    /// There may be more matches than these: a limit was reached.
    truncated: bool,
    /// How many files were not looked at, as too large, not text, not to be read or of a name that
    /// is not UTF-8.
    skipped: usize,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SearchRequest {
    #[serde(rename = "id")]
    _id: IgnoredAny,
    #[serde(rename = "op")]
    _op: IgnoredAny,
    path: Option<String>,
    pattern: Option<String>,
    glob: Option<String>,
    ignore_case: Option<bool>,
    max_matches: Option<i64>,
}

/// The perl classes and word boundaries of RE2 are ASCII; this gives them that meaning where the
/// matcher would take them as Unicode.
fn re2_classes(pattern: &str) -> Cow<'_, str> {
    if !pattern.contains('\\') {
        return Cow::Borrowed(pattern);
    }
    let mut out = String::with_capacity(pattern.len());
    let mut letters = pattern.chars();
    while let Some(letter) = letters.next() {
        if letter != '\\' {
            out.push(letter);
            continue;
        }
        match letters.next() {
            Some('d') => out.push_str("[0-9]"),
            Some('D') => out.push_str("[^0-9]"),
            Some('w') => out.push_str("[0-9A-Za-z_]"),
            Some('W') => out.push_str("[^0-9A-Za-z_]"),
            Some('s') => out.push_str(r"[\t\n\f\r ]"),
            Some('S') => out.push_str(r"[^\t\n\f\r ]"),
            Some('b') => out.push_str(r"(?-u:\b)"),
            Some('B') => out.push_str(r"(?-u:\B)"),
            other => {
                out.push('\\');
                out.extend(other);
            }
        }
    }
    Cow::Owned(out)
}

enum Token {
    Star,
    Any,
    Literal(char),
    Class(bool, Vec<(char, char)>),
}

/// One part of a glob between slashes, in the syntax of Go's path.Match. `None` if it cannot be read.
fn parse_part(part: &str) -> Option<Vec<Token>> {
    let mut letters = part.chars().peekable();
    let mut tokens = Vec::new();
    while let Some(letter) = letters.next() {
        tokens.push(match letter {
            '*' => Token::Star,
            '?' => Token::Any,
            '\\' => Token::Literal(letters.next()?),
            '[' => {
                let negated = letters.next_if_eq(&'^').is_some();
                let mut ranges = Vec::new();
                loop {
                    if !ranges.is_empty() && letters.next_if_eq(&']').is_some() {
                        break;
                    }
                    let mut end = || match letters.next()? {
                        '-' | ']' => None,
                        '\\' => letters.next(),
                        other => Some(other),
                    };
                    let low = end()?;
                    let high = if letters.next_if_eq(&'-').is_some() {
                        match letters.next()? {
                            '-' | ']' => return None,
                            '\\' => letters.next()?,
                            other => other,
                        }
                    } else {
                        low
                    };
                    ranges.push((low, high));
                }
                Token::Class(negated, ranges)
            }
            other => Token::Literal(other),
        });
    }
    Some(tokens)
}

fn matches_part(tokens: &[Token], name: &str) -> bool {
    let (mut token, mut at) = (0, 0);
    // Where to go back to: the token after the last star, and what the star has taken up to.
    let mut star: Option<(usize, usize)> = None;
    while let Some(letter) = name[at..].chars().next() {
        let taken = match tokens.get(token) {
            Some(Token::Star) => {
                star = Some((token + 1, at));
                token += 1;
                continue;
            }
            Some(Token::Any) => true,
            Some(Token::Literal(wanted)) => *wanted == letter,
            Some(Token::Class(negated, ranges)) => {
                ranges
                    .iter()
                    .any(|(low, high)| (*low..=*high).contains(&letter))
                    != *negated
            }
            None => false,
        };
        if taken {
            token += 1;
            at += letter.len_utf8();
        } else if let Some((after, from)) = star {
            let skipped = name[from..].chars().next().map_or(1, char::len_utf8);
            star = Some((after, from + skipped));
            token = after;
            at = from + skipped;
        } else {
            return false;
        }
    }
    tokens[token..].iter().all(|t| matches!(t, Token::Star))
}

/// A glob matched part by part, except that a part "**" takes any number of parts, none included.
/// It follows every way through the pattern at once, so no pattern makes it slow.
struct Glob {
    /// `None` is "**".
    parts: Vec<Option<Vec<Token>>>,
    slashed: bool,
}

impl Glob {
    fn parse(glob: &str) -> Option<Glob> {
        let parts = glob
            .split('/')
            .map(|part| match part {
                "**" => Some(None),
                _ => parse_part(part).map(Some),
            })
            .collect::<Option<Vec<_>>>()?;
        Some(Glob {
            parts,
            slashed: glob.contains('/'),
        })
    }

    fn matches(&self, name: &str) -> bool {
        // at[i] says that the parts before i can take the names seen so far.
        let mut at = vec![false; self.parts.len() + 1];
        at[0] = true;
        let skip = |at: &mut Vec<bool>| {
            for (index, part) in self.parts.iter().enumerate() {
                if at[index] && part.is_none() {
                    at[index + 1] = true;
                }
            }
        };
        skip(&mut at);
        for segment in name.split('/') {
            let mut next = vec![false; self.parts.len() + 1];
            for (index, part) in self.parts.iter().enumerate() {
                if !at[index] {
                    continue;
                }
                match part {
                    None => next[index] = true,
                    Some(tokens) if matches_part(tokens, segment) => next[index + 1] = true,
                    Some(_) => {}
                }
            }
            at = next;
            skip(&mut at);
        }
        at[self.parts.len()]
    }
}

/// A limit was reached, or the search was killed.
struct Enough;

struct Searcher<'a> {
    cancel: &'a Cancel,
    pattern: Regex,
    glob: Option<Glob>,
    start: String,
    left: i64,
    text: usize,
    entries: usize,
    max_entries: usize,
    files: usize,
    /// A directory was not entered, as too far below the start.
    too_deep: bool,
    bytes: u64,
    data: Vec<u8>,
    result: SearchResult,
}

impl Searcher<'_> {
    /// Whether the glob takes the file at `path`. Without a slash it is matched against the file's
    /// own name, and with one against its path from where the search starts. A file that the search
    /// names is matched by its own name.
    fn picks(&self, path: &str) -> bool {
        let Some(glob) = &self.glob else {
            return true;
        };
        if !glob.slashed || path == self.start {
            return glob.matches(path.rsplit('/').next().unwrap_or(path));
        }
        let below = path
            .strip_prefix(self.start.as_str())
            .and_then(|rest| rest.strip_prefix('/'));
        glob.matches(below.unwrap_or(path))
    }

    fn entry(&mut self) -> Result<(), Enough> {
        if self.cancel.is_cancelled() {
            return Err(Enough);
        }
        self.entries += 1;
        if self.entries > self.max_entries {
            self.result.truncated = true;
            return Err(Enough);
        }
        Ok(())
    }

    /// Passes the entries of a directory in the order of their names. It follows no link.
    fn walk(&mut self, directory: OwnedFd, path: &str, depth: usize) -> Result<(), Enough> {
        // No more names are read than one past what the search may still pass.
        let most = self.max_entries - self.entries.min(self.max_entries) + 1;
        let Ok(mut found) = names(directory.as_fd(), most) else {
            // A directory that cannot be read is left out, and counted.
            self.result.skipped += 1;
            return Ok(());
        };
        found.sort_unstable();
        for name in found {
            self.entry()?;
            let Ok(stat) = sys::lstat_at(directory.as_fd(), &name) else {
                self.result.skipped += 1;
                continue;
            };
            let is_directory = kind(stat.st_mode) == libc::S_IFDIR;
            if is_directory && name == b".git" {
                continue;
            }
            if !is_directory && kind(stat.st_mode) != libc::S_IFREG {
                continue;
            }
            // JSON would give the host another name, and nothing below can be read by it.
            let utf8 = std::str::from_utf8(&name);
            let below = match (utf8, path) {
                (Ok(name), ".") => name.to_string(),
                (Ok(name), _) => format!("{path}/{name}"),
                (Err(_), _) => {
                    // A file that the glob does not take is not counted as left out.
                    if is_directory || self.picks(&String::from_utf8_lossy(&name)) {
                        self.result.skipped += 1;
                    }
                    continue;
                }
            };
            if is_directory && depth == MAX_DEPTH {
                // The rest of the tree is still searched.
                self.too_deep = true;
            } else if is_directory {
                let flags = libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW;
                match sys::open_at(directory.as_fd(), &name, flags, 0) {
                    Ok(next) => self.walk(next, &below, depth + 1)?,
                    Err(_) => self.result.skipped += 1,
                }
            } else if self.picks(&below) {
                let opened =
                    sys::open_at(directory.as_fd(), &name, READ_FLAGS | libc::O_NOFOLLOW, 0);
                self.file(opened, below)?;
            }
        }
        Ok(())
    }

    /// Reads a text file that is not too large into `self.data`. All that it reads counts towards
    /// what one search reads; one that is not text is given up after its first bytes.
    fn load(&mut self, opened: io::Result<OwnedFd>) -> bool {
        let Ok(fd) = opened else {
            return false;
        };
        let Ok((mut file, stat)) = regular(fd) else {
            return false;
        };
        if stat.st_size as u64 > MAX_SEARCH_FILE {
            return false;
        }
        self.data.clear();
        let head = (&mut file).take(SNIFF_BYTES).read_to_end(&mut self.data);
        self.bytes += self.data.len() as u64;
        if head.is_err() || self.data.contains(&0) {
            return false;
        }
        let sniffed = self.data.len();
        let rest = file
            .take(MAX_SEARCH_FILE + 1 - sniffed as u64)
            .read_to_end(&mut self.data);
        self.bytes += (self.data.len() - sniffed) as u64;
        rest.is_ok() && self.data.len() as u64 <= MAX_SEARCH_FILE
    }

    fn file(&mut self, opened: io::Result<OwnedFd>, path: String) -> Result<(), Enough> {
        self.files += 1;
        if self.files > MAX_SEARCH_FILES || self.bytes >= MAX_SEARCH_BYTES {
            self.result.truncated = true;
            return Err(Enough);
        }
        if !self.load(opened) {
            self.result.skipped += 1;
            return Ok(());
        }

        let mut total = 0;
        let mut matches = Vec::new();
        // A byte order mark is not part of the first line.
        let text = self
            .data
            .strip_prefix(b"\xef\xbb\xbf")
            .unwrap_or(&self.data);
        for piece in text.split_inclusive(|byte| *byte == b'\n') {
            let line = match piece.strip_suffix(b"\n") {
                // The "\r" of a "\r\n" is part of the line's end.
                Some(line) => line.strip_suffix(b"\r").unwrap_or(line),
                None => piece,
            };
            total += 1;
            if total % 1024 == 0 && self.cancel.is_cancelled() {
                return Err(Enough);
            }
            if self.result.truncated || !self.pattern.is_match(line) {
                continue;
            }
            let (text, cut) = shorten(line);
            if self.left == 0 || text.len() > self.text {
                // Counted on to the end of the file, for its number of lines.
                self.result.truncated = true;
                continue;
            }
            self.left -= 1;
            self.text -= text.len();
            matches.push(Match {
                line: total,
                text,
                // A line that ends in a "\r" of its own is not shown byte for byte, as a read has it.
                cut: cut || line.ends_with(b"\r"),
            });
        }
        if !matches.is_empty() {
            self.result.files.push(FileMatches {
                path,
                hash: sys::hex(&Sha256::digest(&self.data)),
                total_lines: total,
                matches,
            });
        }
        if self.result.truncated {
            return Err(Enough);
        }
        Ok(())
    }
}

/// A line as text of at most `MAX_MATCH_LINE` bytes, and whether that is less than it.
fn shorten(line: &[u8]) -> (String, bool) {
    let mut end = line.len().min(MAX_MATCH_LINE);
    let cut = end < line.len();
    if cut {
        // Back to where a character starts.
        while end > 0 && line[end] & 0xC0 == 0x80 {
            end -= 1;
        }
    }
    match String::from_utf8_lossy(&line[..end]) {
        Cow::Borrowed(text) => (text.to_string(), cut),
        Cow::Owned(text) => (text, true),
    }
}

impl Server {
    /// Looks for a regular expression, which takes linear time, in the lines of the text files under
    /// a path, in the order of their names. It does not follow links, or enter a ".git" directory
    /// below the path.
    pub(crate) fn search(&self, cancel: &Cancel, frame: &[u8]) -> Result<SearchResult, Failure> {
        let request: SearchRequest = decode(frame, "not a search request")?;
        let pattern = request.pattern.unwrap_or_default();
        if pattern.is_empty() || pattern.len() > MAX_PATTERN {
            return Err(fail("bad_request", "the pattern is empty or too long"));
        }
        let max_matches = request.max_matches.unwrap_or(0);
        if !(0..=MAX_MATCHES).contains(&max_matches) {
            return Err(fail("bad_request", "max_matches is out of range"));
        }
        let glob = match request.glob.filter(|glob| !glob.is_empty()) {
            None => None,
            Some(glob) => Some(
                (glob.len() <= 4096)
                    .then(|| Glob::parse(&glob))
                    .flatten()
                    .ok_or_else(|| fail("bad_request", "the glob cannot be read"))?,
            ),
        };
        let pattern = RegexBuilder::new(&re2_classes(&pattern))
            .case_insensitive(request.ignore_case.unwrap_or(false))
            .build()
            .map_err(|error| {
                fail(
                    "bad_request",
                    format!("the pattern is not a regular expression: {error}"),
                )
            })?;
        let start = request.path.filter(|path| !path.is_empty());
        let start = clean_path(start.as_deref().unwrap_or("."))?;
        let root = self.root.as_fd();
        let stat = sys::open_beneath(root, start.as_bytes(), libc::O_PATH)
            .and_then(|fd| sys::fstat(fd.as_raw_fd()))
            .map_err(classify)?;

        let mut search = Searcher {
            cancel,
            pattern,
            glob,
            start: start.clone(),
            left: if max_matches == 0 {
                DEFAULT_MATCHES
            } else {
                max_matches
            },
            text: MAX_MATCH_TEXT,
            entries: 0,
            max_entries: self.max_search_entries,
            files: 0,
            too_deep: false,
            bytes: 0,
            data: Vec::new(),
            result: SearchResult::default(),
        };
        // Reaching a limit leaves the result with what was found, and says so in it.
        if kind(stat.st_mode) != libc::S_IFDIR {
            // The glob picks among files, one that is named included.
            if search.picks(&start) {
                let opened = sys::open_beneath(root, start.as_bytes(), READ_FLAGS);
                let _: Result<(), Enough> = search.file(opened, start);
            }
        } else {
            let flags = libc::O_RDONLY | libc::O_DIRECTORY;
            let directory = sys::open_beneath(root, start.as_bytes(), flags).map_err(classify)?;
            // The start counts as an entry.
            let _: Result<(), Enough> = search
                .entry()
                .and_then(|()| search.walk(directory, &start, 0));
        }
        if cancel.is_cancelled() {
            return Err(stopped());
        }
        search.result.truncated |= search.too_deep;
        Ok(search.result)
    }
}
