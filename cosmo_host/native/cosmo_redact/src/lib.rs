//! Secret redaction for tool output, written from the public token formats.
//!
//! Every byte of a secret span becomes `*` except `\n` and `\r`, so length,
//! byte offsets and line numbers do not change. Three linear passes over one
//! buffer: private keys, prefixed tokens, then values named by their context
//! (bearer header, URL password, assignment). Each pass reads what the earlier
//! ones masked, which is what makes a second scrub a no-op.

use rustler::{Binary, Env, NewBinary};

/// The input term itself when nothing is masked.
#[rustler::nif(schedule = "DirtyCpu")]
fn scrub<'a>(env: Env<'a>, data: Binary<'a>) -> Binary<'a> {
    match redact(data.as_slice()) {
        None => data,
        Some(out) => {
            let mut new = NewBinary::new(env, out.len());
            new.as_mut_slice().copy_from_slice(&out);
            new.into()
        }
    }
}

rustler::init!("Elixir.CosmoHost.Agent.Redact");

/// The input, copied only once a byte has to change.
struct Buf<'a> {
    src: &'a [u8],
    out: Option<Vec<u8>>,
}

impl Buf<'_> {
    fn bytes(&self) -> &[u8] {
        self.out.as_deref().unwrap_or(self.src)
    }

    fn mask(&mut self, from: usize, to: usize) {
        for i in from..to {
            if !matches!(self.bytes()[i], b'\n' | b'\r' | b'*') {
                self.out.get_or_insert_with(|| self.src.to_vec())[i] = b'*';
            }
        }
    }
}

/// `None` when nothing is masked.
fn redact(src: &[u8]) -> Option<Vec<u8>> {
    let mut buf = Buf { src, out: None };
    private_keys(&mut buf);
    tokens(&mut buf);
    named_values(&mut buf);
    buf.out
}

/// The end of the run of bytes from `at` that satisfy `class`.
fn run(b: &[u8], at: usize, class: fn(u8) -> bool) -> usize {
    at + b[at..].iter().take_while(|&&c| class(c)).count()
}

fn starts(b: &[u8], at: usize, prefix: &[u8]) -> bool {
    b[at..].starts_with(prefix)
}

fn alnum(c: u8) -> bool {
    c.is_ascii_alphanumeric()
}

fn url64(c: u8) -> bool {
    alnum(c) || matches!(c, b'_' | b'-')
}

fn blank(c: u8) -> bool {
    matches!(c, b' ' | b'\t')
}

// ---- private keys ----

fn base64(c: u8) -> bool {
    alnum(c) || matches!(c, b'+' | b'/' | b'=')
}

/// The length of the line break at `at`: real, or a literal `\n` / `\r` escape.
fn break_at(b: &[u8], at: usize) -> usize {
    match &b[at..] {
        [b'\r', b'\n', ..] => 2,
        [b'\n' | b'\r', ..] => 1,
        [b'\\', b'r', b'\\', b'n', ..] => 4,
        [b'\\', b'n' | b'r', ..] => 2,
        _ => 0,
    }
}

/// The length of the line break ending at `at`.
fn break_before(b: &[u8], at: usize) -> usize {
    match &b[..at] {
        [.., b'\r', b'\n'] => 2,
        [.., b'\n' | b'\r'] => 1,
        [.., b'\\', b'r', b'\\', b'n'] => 4,
        [.., b'\\', b'n' | b'r'] => 2,
        _ => 0,
    }
}

/// A segment also stops at a quote and at a run of five dashes (a PEM marker).
fn segment_end(b: &[u8], at: usize) -> usize {
    let mut i = at;
    while i < b.len()
        && break_at(b, i) == 0
        && !matches!(b[i], b'"' | b'\'')
        && !starts(b, i, b"-----")
    {
        i += 1;
    }
    i
}

/// Without surrounding blanks, and without the backslash a doubly escaped
/// break leaves behind.
fn trim(b: &[u8], mut from: usize, mut to: usize) -> (usize, usize) {
    while from < to && blank(b[from]) {
        from += 1;
    }
    while to > from && (blank(b[to - 1]) || b[to - 1] == b'\\') {
        to -= 1;
    }
    (from, to)
}

fn material(s: &[u8]) -> bool {
    !s.is_empty() && s.iter().all(|&c| base64(c))
}

/// The end of a `PRIVATE KEY-----` marker whose label starts at `at`.
fn marker_end(b: &[u8], at: usize) -> Option<usize> {
    let end = run(b, at, |c| {
        c.is_ascii_uppercase() || c.is_ascii_digit() || c == b' '
    });
    let label = &b[at..end];
    let key = label.ends_with(b"PRIVATE KEY") || label.ends_with(b"PRIVATE KEY BLOCK");
    (key && starts(b, end, b"-----")).then_some(end + 5)
}

fn private_keys(buf: &mut Buf) {
    let mut i = 0;
    while i < buf.src.len() {
        let b = buf.bytes();
        if b[i] != b'-' {
            i += 1;
        } else if starts(b, i, b"-----BEGIN ") {
            match marker_end(b, i + 11) {
                Some(end) => {
                    key_body(buf, end);
                    i = end;
                }
                None => i += 11,
            }
        } else if starts(b, i, b"-----END ") {
            match marker_end(b, i + 9) {
                Some(end) => {
                    headless_key(buf, i);
                    i = end;
                }
                None => i += 9,
            }
        } else {
            i += 1;
        }
    }
}

/// Masks the body after a BEGIN marker, when key material follows it, up to
/// the first line that is neither blank nor key material.
fn key_body(buf: &mut Buf, mut at: usize) {
    let mut started = false;
    loop {
        let b = buf.bytes();
        let end = segment_end(b, at);
        let (from, to) = trim(b, at, end);
        let seg = &b[from..to];
        if started {
            if material(seg) {
                buf.mask(from, to);
            } else if !seg.is_empty() {
                return;
            }
        } else if material(seg) && seg.len() >= 16 {
            started = true;
            buf.mask(from, to);
        } else if !(seg.is_empty()
            || [
                &b"Proc-Type:"[..],
                b"DEK-Info:",
                b"Comment:",
                b"Version:",
                b"Charset:",
            ]
            .iter()
            .any(|header| seg.starts_with(header)))
        {
            return;
        }
        let step = break_at(buf.bytes(), end);
        if step == 0 {
            return;
        }
        at = end + step;
    }
}

/// Masks the key material just before an END marker: the head was cut off.
fn headless_key(buf: &mut Buf, marker: usize) {
    let b = buf.bytes();
    let mut spans = Vec::new();
    let mut long = false;
    let mut end = marker;
    loop {
        let mut start = end;
        // An earlier marker bounds the walk, which keeps the pass linear.
        while start > 0
            && break_before(b, start) == 0
            && !b[..start].ends_with(b"-----")
            && !matches!(b[start - 1], b'"' | b'\'')
        {
            start -= 1;
        }
        let (from, to) = trim(b, start, end);
        if material(&b[from..to]) {
            long |= to - from >= 16;
            spans.push((from, to));
        } else if from != to {
            break;
        }
        let step = break_before(b, start);
        if step == 0 {
            break;
        }
        end = start - step;
    }
    if long {
        for (from, to) in spans {
            buf.mask(from, to);
        }
    }
}

// ---- prefixed tokens ----

/// Not inside a longer word; a literal `\n`, `\r` or `\t` escape ends one, and
/// so does a terminal color code.
fn boundary(b: &[u8], at: usize) -> bool {
    at == 0
        || !alnum(b[at - 1])
        || (at >= 2 && b[at - 2] == b'\\' && b"nrt".contains(&b[at - 1]))
        || color_ends(&b[..at])
}

/// Whether `s` ends in `ESC [ digits ; … m`; the bound keeps the pass linear.
fn color_ends(s: &[u8]) -> bool {
    let [head @ .., b'm'] = s else { return false };
    let params = head
        .iter()
        .rev()
        .take(32)
        .take_while(|&&c| c.is_ascii_digit() || c == b';')
        .count();
    head[..head.len() - params].ends_with(b"\x1b[")
}

/// The span to mask for a token starting at `at`, or where to scan next.
fn token(b: &[u8], at: usize) -> Result<(usize, usize), usize> {
    let next = Err(at + 1);
    let body = |skip: usize, class: fn(u8) -> bool, min: usize| {
        let from = at + skip;
        let end = run(b, from, class);
        if end - from >= min {
            Ok((from, end))
        } else {
            next
        }
    };
    let exact = |skip: usize, class: fn(u8) -> bool, len: usize| {
        let from = at + skip;
        match b.get(from..from + len) {
            Some(s) if s.iter().all(|&c| class(c)) => Ok((from, from + len)),
            _ => next,
        }
    };
    match b[at] {
        b'g' if starts(b, at, b"github_pat_") => body(11, |c| alnum(c) || c == b'_', 22),
        b'g' if matches!(
            &b[at..],
            [_, b'h', b'p' | b'o' | b'u' | b's' | b'r', b'_', ..]
        ) =>
        {
            body(4, alnum, 36)
        }
        b's' if starts(b, at, b"sk-") && boundary(b, at) => {
            let skip = if starts(b, at, b"sk-ant-") { 7 } else { 3 };
            body(skip, url64, 20)
        }
        b'A' if (starts(b, at, b"AKIA") || starts(b, at, b"ASIA")) && boundary(b, at) => {
            exact(4, |c| c.is_ascii_uppercase() || c.is_ascii_digit(), 16)
        }
        b'A' if starts(b, at, b"AIza") && boundary(b, at) => exact(4, url64, 35),
        b'x' if matches!(
            &b[at..],
            [_, b'o', b'x', b'a' | b'b' | b'p' | b'r' | b's', b'-', ..]
        ) =>
        {
            body(5, |c| alnum(c) || c == b'-', 10)
        }
        b'e' if starts(b, at, b"eyJ") && boundary(b, at) => jwt(b, at),
        _ => next,
    }
}

/// Three base64url parts. A later `eyJ` inside the first part would read the
/// same dots, so a miss resumes after that part and the scan stays linear.
fn jwt(b: &[u8], at: usize) -> Result<(usize, usize), usize> {
    let head = run(b, at, url64);
    let mut end = head;
    for _ in 0..2 {
        if b.get(end) != Some(&b'.') {
            return Err(head);
        }
        let part = end + 1;
        end = run(b, part, url64);
        if end - part < 4 {
            return Err(head);
        }
    }
    Ok((at + 3, end))
}

fn tokens(buf: &mut Buf) {
    let mut i = 0;
    while i < buf.src.len() {
        match token(buf.bytes(), i) {
            Ok((from, to)) => {
                buf.mask(from, to);
                i = to;
            }
            Err(next) => i = next,
        }
    }
}

// ---- values named by their context ----

fn value_byte(c: u8) -> bool {
    alnum(c) || matches!(c, b'_' | b'+' | b'/' | b'=' | b'.' | b'-')
}

/// Past an optional quote, itself optionally escaped.
fn quote(b: &[u8], at: usize) -> usize {
    match &b[at..] {
        [b'\\', b'"' | b'\'', ..] => at + 2,
        [b'"' | b'\'', ..] => at + 1,
        _ => at,
    }
}

fn interpolated(s: &[u8]) -> bool {
    s.windows(2).any(|w| w == b"#{" || w == b"${")
}

/// The SCREAMING_SNAKE name of an environment variable.
fn env_name(s: &[u8]) -> bool {
    s.first().is_some_and(u8::is_ascii_uppercase)
        && s.iter()
            .all(|&c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == b'_')
        && s.contains(&b'_')
}

/// A value that only says where the secret is: a variable or template reference.
fn reference(s: &[u8]) -> bool {
    interpolated(s)
        || matches!(s, [b'$', head, rest @ ..]
            if (head.is_ascii_alphabetic() || *head == b'_')
                && rest.iter().all(|&c| alnum(c) || c == b'_'))
        || (s.starts_with(b"$(") && s.ends_with(b")"))
        || (s.starts_with(b"{{") && s.ends_with(b"}}"))
}

/// lower_snake_case words, each with at most a short digit suffix.
fn snake_name(s: &[u8]) -> bool {
    s.split(|&c| c == b'_').all(|word| {
        let letters = word.iter().take_while(|c| c.is_ascii_lowercase()).count();
        let digits = &word[letters..];
        digits.len() <= 4 && digits.iter().all(u8::is_ascii_digit)
    }) && s.contains(&b'_')
}

/// A CamelCase type name such as `OAuth2PasswordBearer`: real words (two or
/// more lowercase letters after a capital) and only a few digits.
fn type_name(s: &[u8]) -> bool {
    let (mut digits, mut lower) = (0, 0);
    for &c in s {
        match c {
            b'a'..=b'z' => lower += 1,
            _ if lower == 1 || !alnum(c) => return false,
            _ => {
                digits += usize::from(c.is_ascii_digit());
                lower = 0;
            }
        }
    }
    s.first().is_some_and(u8::is_ascii_uppercase) && lower != 1 && digits <= 4
}

/// An alphanumeric name ending in a capitalized word, with few digits, such as
/// `Ed25519SecretKey` or `accessTokenV2Response`.
fn camel_name(s: &[u8]) -> bool {
    // `all` first: it stops at the first `=`, which keeps the pass linear.
    if !s.first().is_some_and(u8::is_ascii_alphabetic) || !s.iter().all(|&c| alnum(c)) {
        return false;
    }
    let tail = s
        .iter()
        .rev()
        .take_while(|c| c.is_ascii_lowercase())
        .count();
    tail >= 2
        && tail < s.len()
        && s[s.len() - tail - 1].is_ascii_uppercase()
        && s.iter().filter(|c| c.is_ascii_digit()).count() <= 5
}

fn bearer(b: &[u8], at: usize) -> Option<(usize, usize)> {
    let word = |at: usize, word: &[u8]| {
        b.get(at..at + word.len())
            .is_some_and(|s| s.eq_ignore_ascii_case(word))
    };
    if !word(at, b"authorization") {
        return None;
    }
    let colon = run(b, quote(b, at + 13), blank);
    if b.get(colon) != Some(&b':') {
        return None;
    }
    let scheme = run(b, quote(b, run(b, colon + 1, blank)), blank);
    if !word(scheme, b"bearer ") {
        return None;
    }
    let from = run(b, scheme + 7, blank);
    let end = run(b, from, |c| value_byte(c) || c == b'~');
    (end - from >= 16).then_some((from, end))
}

/// The password of `scheme://user:password@host`; `at` is at the `://`.
fn url_password(b: &[u8], at: usize) -> Option<(usize, usize)> {
    let from = at + 3;
    let mut end = from;
    while end < b.len() {
        let c = b[end];
        if c.is_ascii_whitespace()
            || matches!(c, b'/' | b'?' | b'"' | b'\'' | b'<' | b'>')
            || (c == b'#' && b.get(end + 1) != Some(&b'{'))
        {
            break;
        }
        end += 1;
    }
    let host = from + b[from..end].iter().rposition(|&c| c == b'@')?;
    let password = from + b[from..host].iter().position(|&c| c == b':')? + 1;
    (password < host && !reference(&b[password..host])).then_some((password, host))
}

/// Each key name with the word a snake_case constant naming it repeats; a
/// password key has none and gets no identifier exemption.
const KEYS: [(&[u8], Option<&[u8]>); 12] = [
    (b"secret_access_key", Some(b"secret")),
    (b"secret_key_base", Some(b"secret")),
    (b"secret_key", Some(b"secret")),
    (b"secret", Some(b"secret")),
    (b"password", None),
    (b"passwd", None),
    (b"api_key", Some(b"key")),
    (b"private_key", Some(b"key")),
    (b"encryption_key", Some(b"key")),
    (b"connector_key", Some(b"key")),
    (b"auth_token", Some(b"token")),
    (b"token", Some(b"token")),
];

/// The longest `_SUFFIX` of an environment name; the bound keeps the pass linear.
const SUFFIX: usize = 64;

/// Where the key name `key` starting at `at` ends. Case is ignored, and each
/// `_` may be `-` or left out.
fn key_end(b: &[u8], mut at: usize, key: &[u8]) -> Option<usize> {
    for &k in key {
        match b.get(at) {
            Some(&c) if c.to_ascii_lowercase() == k || (k == b'_' && c == b'-') => at += 1,
            _ if k == b'_' => {}
            _ => return None,
        }
    }
    Some(at)
}

fn password_byte(c: u8) -> bool {
    value_byte(c) || b"!@#$%^&*~?".contains(&c)
}

/// One unquoted run, read once however many assignments sit inside it.
#[derive(Default)]
struct Unquoted {
    start: usize,
    end: usize,
    /// `end` without trailing dots.
    kept: usize,
    /// Positions of the last digit, the last dot, and the last byte that stops
    /// a dotted identifier chain.
    digit: Option<usize>,
    dot: Option<usize>,
    bad: Option<usize>,
    /// A `,` or a closing bracket follows: an argument, field or list item.
    delimited: bool,
}

impl Unquoted {
    fn read(b: &[u8], start: usize, class: fn(u8) -> bool) -> Self {
        let end = run(b, start, class);
        let mut kept = end;
        while kept > start && b[kept - 1] == b'.' {
            kept -= 1;
        }
        let mut read = Unquoted {
            start,
            end,
            kept,
            delimited: matches!(b.get(run(b, end, blank)), Some(b',' | b')' | b']' | b'}')),
            ..Unquoted::default()
        };
        for i in start..kept {
            match b[i] {
                b'0'..=b'9' => read.digit = Some(i),
                b'.' => {
                    read.dot = Some(i);
                    if !matches!(b.get(i + 1), Some(&c) if c.is_ascii_alphabetic() || c == b'_') {
                        read.bad = Some(i);
                    }
                }
                b'_' => {}
                c if !c.is_ascii_alphabetic() => read.bad = Some(i),
                _ => {}
            }
        }
        read
    }

    /// Whether the value from `from` to the end of the run is a secret. In
    /// code (`x = y`, `f(k=y)`) an identifier's shape names a variable or a
    /// type; in `.env`, YAML and JSON the same shape can be the secret itself.
    fn secret(&self, b: &[u8], from: usize, code: bool) -> bool {
        let after = |p: Option<usize>| p.is_some_and(|p| p >= from);
        let chain = (b[from].is_ascii_alphabetic() || b[from] == b'_')
            && after(self.dot)
            && !after(self.bad);
        if self.end - from < 16
            || !after(self.digit)
            || chain
            || matches!(b.get(self.end), Some(b'(' | b'['))
        {
            return false;
        }
        // Each check stops at the first `=`, so a run of many assignments is
        // still read in linear time.
        let value = &b[from..self.kept.max(from)];
        !(code && (env_name(value) || snake_name(value) || type_name(value) || camel_name(value)))
    }
}

/// Where the value after the key name `at..end` starts, whether it follows a
/// spaced `=`, and the key's word (`None` for a password).
fn separator<'k>(
    b: &[u8],
    at: usize,
    mut end: usize,
    mut word: Option<&'k [u8]>,
) -> Option<(usize, bool, Option<&'k [u8]>)> {
    // `SUBSTRATE_TOKEN_GROK_BOT`: an environment name goes on after the key.
    if b.get(end) == Some(&b'_') && !b[at..end].iter().any(u8::is_ascii_lowercase) {
        let len = b[end..]
            .iter()
            .take(SUFFIX)
            .take_while(|&&c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == b'_')
            .count();
        let suffix = &b[end..end + len];
        if suffix.windows(4).any(|w| w == b"PASS") || suffix.windows(3).any(|w| w == b"PWD") {
            word = None;
        }
        end += len;
    }
    let sep = run(b, quote(b, end), blank);
    match &b[sep..] {
        [b'=', b'>', ..] | [b':', b'=', ..] => Some((sep + 2, false, word)),
        [b'=', rest @ ..] => {
            let spaced = blank(b[sep - 1]) && rest.first().is_some_and(|&c| blank(c));
            Some((sep + 1, spaced, word))
        }
        [b':', ..] => Some((sep + 1, false, word)),
        _ => None,
    }
}

/// A quoted constant such as `"expired_token"` under a key that says `token`.
fn names_the_key(s: &[u8], word: &[u8]) -> bool {
    snake_name(s) && !s.iter().any(u8::is_ascii_digit) && s.windows(word.len()).any(|w| w == word)
}

/// The value of an assignment whose key name starts at `at`. `seen` holds the
/// last unquoted run of each byte class: other keys first, then passwords.
fn assignment(b: &[u8], at: usize, seen: &mut [Unquoted; 2]) -> Option<(usize, usize)> {
    let (after, spaced, word) = match &b[at..] {
        [b'_', b'P', b'A', b'S', b'S', ..] => separator(b, at, at + 5, None),
        [b'_', b'P', b'W', b'D', ..] => separator(b, at, at + 4, None),
        _ => KEYS
            .iter()
            .find_map(|&(key, word)| separator(b, at, key_end(b, at, key)?, word)),
    }?;
    let value = run(b, after, blank);
    let inside = quote(b, value);
    if inside > value {
        let mark = b[inside - 1];
        // A passphrase has spaces. Each scan stops at the next `mark`, so the
        // pass stays linear.
        let phrase = matches!(word, None | Some(b"secret"));
        let mut end = inside;
        while end < b.len()
            && b[end] != mark
            && !matches!(b[end], b'\n' | b'\r')
            && (phrase || !b[end].is_ascii_whitespace())
        {
            end += 1;
        }
        if b.get(end) != Some(&mark) {
            return None;
        }
        if inside - value == 2 && b[end - 1] == b'\\' {
            end -= 1;
        }
        let held = &b[inside..end];
        // A blank at either end is code between two strings, not a passphrase.
        let secret = held.len() >= 12
            && !held.first().copied().is_some_and(blank)
            && !held.last().copied().is_some_and(blank)
            && !reference(held)
            && !env_name(held)
            && !word.is_some_and(|word| names_the_key(held, word));
        return secret.then_some((inside, end));
    }
    if !b.get(value).is_some_and(|&c| value_byte(c)) {
        return None;
    }
    let password = word.is_none();
    let seen = &mut seen[usize::from(password)];
    if value < seen.start || value >= seen.end {
        let class = if password { password_byte } else { value_byte };
        *seen = Unquoted::read(b, value, class);
    }
    let code = !password && (spaced || seen.delimited);
    seen.secret(b, value, code).then_some((value, seen.end))
}

fn named_values(buf: &mut Buf) {
    let mut seen = <[Unquoted; 2]>::default();
    let mut i = 0;
    while i < buf.src.len() {
        let b = buf.bytes();
        let hit = match b[i].to_ascii_lowercase() {
            b':' if starts(b, i, b"://") => url_password(b, i),
            b'a' => bearer(b, i).or_else(|| assignment(b, i, &mut seen)),
            b'c' | b'e' | b'p' | b's' | b't' | b'_' => assignment(b, i, &mut seen),
            _ => None,
        };
        match hit {
            Some((from, to)) => {
                buf.mask(from, to);
                i = to.max(i + 1);
            }
            None => i += 1,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::redact;

    fn scrub(data: &[u8]) -> Vec<u8> {
        redact(data).unwrap_or_else(|| data.to_vec())
    }

    /// Scrubs `text`, which must lose every secret, keep its shape and be stable.
    fn masked(text: &str, secrets: &[&str]) -> String {
        let out = String::from_utf8(scrub(text.as_bytes())).unwrap();
        assert_eq!(out.len(), text.len(), "{out}");
        assert_eq!(
            out.matches('\n').count(),
            text.matches('\n').count(),
            "{out}"
        );
        for secret in secrets {
            assert!(!out.contains(secret), "{secret} survived in {out}");
        }
        assert_eq!(scrub(out.as_bytes()), out.as_bytes(), "not stable: {out}");
        out
    }

    #[test]
    fn prefixed_tokens() {
        let body = "a1B2".repeat(10);
        for prefix in [
            "ghp_",
            "gho_",
            "ghu_",
            "ghs_",
            "ghr_",
            "github_pat_",
            "sk-",
            "sk-ant-",
            "xoxb-",
        ] {
            let out = masked(&format!("x {prefix}{body} y"), &[&body]);
            assert!(
                out.starts_with(&format!("x {prefix}*")) && out.ends_with("* y"),
                "{out}"
            );
        }
        for (prefix, body) in [("AKIA", "Q7".repeat(8)), ("ASIA", "Q7".repeat(8))] {
            masked(&format!("id={prefix}{body}\n"), &[&body]);
        }
        let google = "a1_-b".repeat(7);
        masked(&format!("AIza{google}"), &[&google]);
        let jwt = format!("eyJ{body}.{body}.{body}");
        masked(&format!("got {jwt}."), &[&body]);
        masked(&format!("{{\"log\":\"\\nsk-{body}\"}}"), &[&body]);
        masked(&format!("\x1b[1;32msk-{body}\x1b[0m"), &[&body]);
    }

    #[test]
    fn blank_lines_inside_a_key_body() {
        let line = "MIIEowIBAAKCAQEA0Z3VS5JJcds3".repeat(2);
        let next = "q9XvTn2LmYb4HcJ8RwKd".repeat(2);
        let begin = concat!("-----BEGIN ", "RSA PRIVATE KEY-----");
        let end = "-----END RSA PRIVATE KEY-----";
        for text in [
            format!("{begin}\n{line}\n\n{next}\n{end}\n"),
            format!("{begin}\\n{line}\\n\\n{next}\\n{end}"),
            // The head or the tail was cut off.
            format!("{line}\n\n{next}\n{end}\n"),
            format!("{begin}\n{line}\n \n{next}\n"),
        ] {
            masked(&text, &[&line, &next]);
        }
        let out = masked(&format!("{begin}\n{line}\n\nnot a key\n{next}\n"), &[&line]);
        assert!(out.contains(&next), "{out}");
    }

    #[test]
    fn named_values_are_masked() {
        let value = "hunter2hunter2hunter2";
        for text in [
            format!("Authorization: Bearer {value}\n"),
            format!("postgres://admin:{value}@db:5432/app"),
            format!("{{\"password\": \"{value}\"}}"),
            format!("{{\\\"password\\\": \\\"{value}\\\"}}"),
            format!("AWS_SECRET_ACCESS_KEY={value}\n"),
            format!("Api-Key: '{value}'"),
            format!("client_secret = {value}"),
            format!("{{\"SecretAccessKey\": \"{value}\"}}"),
            format!("{{\"apiKey\": \"{value}\"}}"),
            format!("secretKey = \"{value}\""),
            format!("APIKEY={value}\n"),
            format!("%{{\"password\" => \"{value}\"}}"),
            format!("password := \"{value}\""),
        ] {
            masked(&text, &[value]);
        }
    }

    /// Outside code an identifier-shaped value can be the password itself.
    #[test]
    fn identifier_shaped_values_are_masked_outside_code() {
        for (text, secret) in [
            ("PASSWORD=Summer2024Password\n", "Summer2024Password"),
            ("password: Summer2024Password\n", "Summer2024Password"),
            (
                "DB_PASSWORD=correct_horse_battery_staple42\n",
                "correct_horse_battery_staple42",
            ),
        ] {
            masked(text, &[secret]);
        }
    }

    #[test]
    fn private_keys() {
        let line = "MIIEowIBAAKCAQEA0Z3VS5JJcds3".repeat(2);
        let tail = "q1w2";
        // Split so that secret scanners do not read a key here.
        let begin = concat!("-----BEGIN ", "RSA PRIVATE KEY-----");
        let end = "-----END RSA PRIVATE KEY-----";
        for text in [
            format!("{begin}\n{line}\n{tail}\n{end}\nafter\n"),
            format!("{begin}\r\n{line}\r\n{tail}\r\n{end}\r\n"),
            format!("{begin}\nProc-Type: 4,ENCRYPTED\nDEK-Info: AES,00\n\n{line}\n{tail}\n{end}\n"),
            format!("{{\"private_key\": \"{begin}\\n{line}\\n{tail}\\n{end}\\n\"}}"),
            format!("{begin}\n{line}\n{tail}\n"),
            format!("{line}\n{tail}\n{end}\n"),
        ] {
            let out = masked(&text, &[&line, tail]);
            assert_eq!(out.contains(begin), text.contains(begin), "{out}");
            assert_eq!(out.contains(end), text.contains(end), "{out}");
        }
    }

    #[test]
    fn leaves_what_is_not_a_secret() {
        for text in [
            "sha256: 9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08\n",
            "commit 3f786850e387550fdab836ed7e6dc881de23001b\n",
            "id 550e8400-e29b-41d4-a716-446655440000\n",
            "API_KEY = System.get_env(\"X\")\n",
            "token = Base.url_encode64(bytes)\n",
            "token = conn.assigns.session_token_v2\n",
            "token: \"#{state.token}\"\n",
            "url = \"https://user:${DB_PASSWORD}@host/db\"\n",
            concat!(
                "header = \"-----BEGIN ",
                "RSA PRIVATE KEY-----\"\ndo_something_with_it()\n"
            ),
            concat!(
                "-----BEGIN ",
                "RSA PRIVATE KEY-----\ndefp other(value) do\n"
            ),
            "a task-list-of-things-that-is-long\n",
            "TOKEN=\"$GITHUB_TOKEN\"\n",
            "API_TOKEN=\"$CLOUDFLARE_API_TOKEN\"\n",
            "token: \"$(pass-show-token)\"\n",
            "token: \"{{.Values.token}}\"\n",
            "token: \"COSMO_NOMAD_TOKEN\"\n",
            "url = \"https://user:$DB_PASSWORD@host/db\"\n",
            "token = session_token_v2\n",
            "token = OAuth2PasswordBearer\n",
        ] {
            assert_eq!(redact(text.as_bytes()), None, "{text}");
        }
    }

    #[test]
    fn longer_key_names_and_environment_suffixes() {
        let value = "q7Rk2mV9xLp4Tn8sWz3b";
        for name in [
            "SECRET_KEY_BASE",
            "PRIVATE_KEY",
            "ENCRYPTION_KEY",
            "ULTRATHINK_CONNECTOR_KEY",
            "SUBSTRATE_TOKEN_GROK_BOT",
            "SMTP_PASS",
            "DB_PWD",
            "REDIS_PASS_REPLICA",
        ] {
            masked(&format!("{name}={value}\n"), &[value]);
        }
        for name in ["secret_key_base", "secretKeyBase", "private_key"] {
            masked(&format!("{name}: \"{value}\"\n"), &[value]);
        }
        let hex = format!("0x{}", "4c0883a6".repeat(8));
        masked(&format!("PRIVATE_KEY={hex}\n"), &[&hex]);
    }

    #[test]
    fn quoted_passphrases_with_spaces() {
        let phrase = "correct horse battery staple";
        for text in [
            format!("password: \"{phrase}\"\n"),
            format!("{{\"client_secret\": \"{phrase}\"}}"),
            format!("SMTP_PASS='{phrase}'\n"),
        ] {
            masked(&text, &[phrase, "horse"]);
        }
        for text in [
            "url = \"password=\" <> value <> \"&next=1\"\n",
            "log(\"wrong password: \", user, \"again\")\n",
            "token: \"expired or revoked token\"\n",
            "password: \"unterminated passphrase\n\"\n",
        ] {
            assert_eq!(redact(text.as_bytes()), None, "{text}");
        }
    }

    #[test]
    fn passwords_with_punctuation() {
        for (text, secret) in [
            ("DB_PASSWORD=Xy7!kLm9@Qp2$Rt5vB8n\n", "Xy7!kLm9@Qp2$Rt5vB8n"),
            ("PASSWORD=Sup3rS3cretP@ssw0rd2024\n", "ssw0rd2024"),
            ("POSTGRES_PASSWORD=hunter2hunter22!\n", "hunter2hunter22!"),
            ("password: Tr0ub4dor&3xyzzyplugh\n", "3xyzzyplugh"),
            ("SECRET_PASSWD=abcd1234abcd1234#%^*~?\n", "#%^*~?"),
            ("SMTP_PASS=Xy7!kLm9@Qp2$Rt5vB8n\n", "Rt5vB8n"),
        ] {
            masked(text, &[secret]);
        }
    }

    /// INI and `.properties` files write a spaced `=` too.
    #[test]
    fn passwords_get_no_identifier_exemption() {
        for secret in ["SuperSecret2024Pass", "correct_horse_battery_staple42"] {
            masked(&format!("[client]\npassword = {secret}\n"), &[secret]);
            masked(&format!("passwd={secret},\n"), &[secret]);
        }
    }

    #[test]
    fn pgp_private_key_blocks() {
        let line = "lQOYBGZ0a1sBCADQ3k9s".repeat(3);
        let text = format!(
            "-----BEGIN {}\nVersion: GnuPG v2\nCharset: utf-8\n\n\
             {line}\n=a1B2\n-----END PGP PRIVATE KEY BLOCK-----\n",
            "PGP PRIVATE KEY BLOCK-----"
        );
        let out = masked(&text, &[&line, "=a1B2"]);
        assert!(out.contains("Version: GnuPG v2"), "{out}");
    }

    #[test]
    fn source_references_and_key_naming_constants() {
        for text in [
            "    secret_key: Secp256k1SecretKey,\n",
            "    secret_key: Ed25519SecretKey,\n",
            "def f(token: OAuth2PasswordBearer):\n",
            "requests.get(url, auth_token=oauth2_access_token)\n",
            "{ token: accessTokenV2Response }\n",
            "[token: hashed_token_sha256 ]\n",
            "Self::Token => \"azure_storage_token\",\n",
            "ExpiredToken => \"expired_token\",\n",
            "%{invalid_token: \"token_is_invalid_or_expired\"}\n",
            "SECRET_KEY = 'aws_secret_access_key'\n",
        ] {
            assert_eq!(redact(text.as_bytes()), None, "{text}");
        }
        for (text, secret) in [
            ("token: a8f3k2j9d8s7f6g5h4,\n", "a8f3k2j9d8s7f6g5h4"),
            (
                "token = \"correct_horse_battery\"\n",
                "correct_horse_battery",
            ),
            ("password: \"expired_password\"\n", "expired_password"),
        ] {
            masked(text, &[secret]);
        }
    }

    #[test]
    fn many_assignments_in_one_run_stay_linear() {
        for unit in ["TOKEN_", "_PASS_", "password=token=", "token=_"] {
            let mut text = unit.repeat((1 << 20) / unit.len());
            text.push_str(&".".repeat(1 << 16));
            text.push_str(&" ".repeat(1 << 16));
            let started = std::time::Instant::now();
            redact(text.as_bytes());
            assert!(started.elapsed().as_secs() < 30, "{:?}", started.elapsed());
        }
    }

    /// A quadratic walk back from each marker takes minutes here.
    #[test]
    fn many_end_markers_on_one_line_stay_linear() {
        let marker = "-----END PRIVATE KEY-----";
        let text = marker.repeat((1 << 20) / marker.len());
        let started = std::time::Instant::now();
        assert_eq!(redact(text.as_bytes()), None);
        assert!(started.elapsed().as_secs() < 30, "{:?}", started.elapsed());
    }

    #[test]
    fn non_utf8_input() {
        let mut text = vec![0xff, 0xfe, b' '];
        text.extend_from_slice(b"ghp_");
        text.extend_from_slice(&[b'a'; 36]);
        text.push(0x80);
        let out = scrub(&text);
        assert_eq!(&out[..7], &text[..7]);
        assert_eq!(&out[7..43], &[b'*'; 36]);
        assert_eq!(out[43], 0x80);
    }
}
