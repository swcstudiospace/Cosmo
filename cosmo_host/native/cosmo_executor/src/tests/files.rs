// Origin: wanda

//! Read, write, stat, list and search, through a served host.

use std::ffi::{CString, OsStr};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{symlink, PermissionsExt};

use serde_json::{json, Value};

use super::*;
use crate::cancel::{Cancel, Cause};
use crate::fs::stage;

fn write(path: &str, data: &str, expect_hash: &str) -> Value {
    json!({"path": path, "data_b64": b64(data.as_bytes()), "expect_hash": expect_hash})
}

fn names(listed: &Value) -> Vec<&str> {
    listed["entries"]
        .as_array()
        .unwrap()
        .iter()
        .map(|entry| entry["name"].as_str().unwrap())
        .collect()
}

#[test]
fn files_are_written_only_over_what_the_caller_expects() {
    let mut host = Host::greeted();
    let written = host.ok("1", "write", write("src/a.txt", "one", "absent"));
    assert_eq!(written, json!({"hash": hash_of("one"), "size": 3}));
    let over = write("src/a.txt", "two", "absent");
    assert_eq!(
        host.code("2", "write", over),
        "conflict",
        "over a file that is there"
    );
    let stale = write("src/a.txt", "two", &hash_of("other"));
    assert_eq!(
        host.code("3", "write", stale),
        "conflict",
        "over a changed file"
    );
    let path = host.path("src/a.txt");
    assert_eq!(content(&path), "one");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    host.ok("4", "write", write("src/a.txt", "two", &hash_of("one")));
    let mode = std::fs::metadata(&path).unwrap().permissions().mode();
    assert_eq!((mode & 0o7777, content(&path).as_str()), (0o755, "two"));
    let left = std::fs::read_dir(host.path("src")).unwrap().count();
    assert_eq!(left, 1, "something was left behind");
}

#[test]
fn read_stat_and_list() {
    let mut host = Host::greeted();
    std::fs::write(host.path("a"), "0123456789").unwrap();
    symlink("a", host.path("link")).unwrap();
    let pipe = CString::new(host.path("pipe").as_os_str().as_bytes()).unwrap();
    // SAFETY: the path ends in a null byte.
    assert_eq!(unsafe { libc::mkfifo(pipe.as_ptr(), 0o644) }, 0);

    let read = host.ok(
        "1",
        "read",
        json!({"path": "link", "offset": 2, "limit": 3}),
    );
    assert_eq!(
        read,
        json!({"data_b64": b64(b"234"), "size": 10, "eof": false, "hash": hash_of("0123456789")})
    );
    let read = host.ok("2", "read", json!({"path": "a", "offset": 40}));
    assert_eq!(
        (&read["data_b64"], &read["eof"]),
        (&json!(""), &json!(true))
    );
    // A pipe with no writer would hold an ordinary open for ever.
    assert_eq!(
        host.code("3", "read", json!({"path": "pipe"})),
        "not_a_file"
    );
    let over = write("link", "x", &hash_of("0123456789"));
    assert_eq!(
        host.code("4", "write", over),
        "not_a_file",
        "a link was written over"
    );
    let found = host.ok("5", "stat", json!({"path": "link"}));
    assert_eq!(found["kind"], "link");
    assert!(found.get("name").is_none());
    let listed = host.ok("6", "list", json!({"path": "."}));
    assert_eq!(names(&listed), ["a", "link", "pipe"]);
    assert_eq!(
        (&listed["truncated"], &listed["entries"][2]["kind"]),
        (&json!(false), &json!("other"))
    );
    let listed = host.ok("7", "list", json!({"path": ".", "limit": 2}));
    assert_eq!(
        (names(&listed).len(), &listed["truncated"]),
        (2, &json!(true))
    );
    assert_eq!(host.code("8", "read", json!({"path": "gone"})), "not_found");
}

#[test]
fn nothing_leaves_the_work_tree() {
    let mut host = Host::greeted();
    let outside = TempDir::new();
    let secret = outside.path().join("secret");
    std::fs::write(&secret, "s").unwrap();
    // Both directories are in the same temporary directory.
    let relative = format!(
        "../{}",
        outside.path().file_name().unwrap().to_str().unwrap()
    );
    symlink(outside.path(), host.path("absolute")).unwrap();
    symlink(&relative, host.path("relative")).unwrap();
    symlink(&secret, host.path("file")).unwrap();

    let secret_name = secret.to_str().unwrap().to_string();
    let paths = [
        secret_name,
        format!("{relative}/secret"),
        format!("a/../{relative}/secret"),
        "absolute/secret".into(),
        "relative/secret".into(),
        "file".into(),
    ];
    for path in &paths {
        let read = host.code("r", "read", json!({"path": path}));
        assert_eq!(read, "outside_tree", "read {path}");
        let written = host.code("w", "write", write(path, "x", &hash_of("s")));
        // A final link is refused as a link before it is followed.
        assert!(
            written == "outside_tree" || written == "not_a_file",
            "write {path}: {written}"
        );
    }
    for path in ["absolute/new", "relative/new", &format!("{relative}/new")] {
        let made = host.code("n", "write", write(path, "x", "absent"));
        assert_eq!(made, "outside_tree", "{path}");
    }
    for path in [
        "..",
        "absolute",
        "relative",
        outside.path().to_str().unwrap(),
    ] {
        assert_eq!(
            host.code("l", "list", json!({"path": path})),
            "outside_tree",
            "list {path}"
        );
        let fields = json!({"argv": ["true"], "cwd": path});
        assert_eq!(host.code("c", "exec", fields), "outside_tree", "cwd {path}");
    }
    assert_eq!(content(&secret), "s", "the file outside was changed");
    let left = std::fs::read_dir(outside.path()).unwrap().count();
    assert_eq!(left, 1, "something was made outside");
}

/// A link that stays inside the tree is followed by read, list and cwd.
#[test]
fn a_relative_link_inside_the_tree_is_followed() {
    let mut host = Host::greeted();
    file(host.dir.path(), "real/a", "in");
    symlink("real", host.path("alias")).unwrap();
    assert_eq!(
        host.ok("1", "read", json!({"path": "alias/a"}))["data_b64"],
        b64(b"in")
    );
    assert_eq!(
        names(&host.ok("2", "list", json!({"path": "alias"}))),
        ["a"]
    );
    let ran = host.ask("3", "exec", json!({"argv": ["cat", "a"], "cwd": "alias"}));
    assert_eq!(ran.stdout, "in");
}

#[test]
fn a_killed_write_leaves_the_file_as_it_was() {
    let dir = TempDir::new();
    let server = Server::new(dir.path(), TOKEN).unwrap();
    let cancel = Cancel::new();
    cancel.cancel(Cause::Killed);
    let frame = br#"{"id":"1","op":"write","path":"a","data_b64":"eA==","expect_hash":"absent"}"#;
    let failure = server.write(&cancel, frame).err().expect("written");
    assert_eq!(failure.code, "killed");
    assert_eq!(
        std::fs::read_dir(dir.path()).unwrap().count(),
        0,
        "something was made"
    );
}

#[test]
fn a_read_by_lines_gives_whole_lines() {
    let mut host = Host::greeted();
    let text = "one\ntwo\r\nthree\n\nfive";
    file(host.dir.path(), "a", text);
    // Longer than one piece of the scan, so that lines cross pieces.
    let long = "x".repeat(100 << 10);
    file(host.dir.path(), "long", &format!("a\n{long}\nb\n"));
    file(host.dir.path(), "empty", "");

    let mut read = |path: &str, mut fields: Value| {
        fields["path"] = json!(path);
        host.ok("r", "read", fields)
    };
    for (fields, wanted, lines, eof, cut) in [
        (json!({"from_line": 1}), text, 5, true, false),
        (
            json!({"from_line": 2, "max_lines": 2}),
            "two\r\nthree\n",
            2,
            false,
            false,
        ),
        (json!({"from_line": 5}), "five", 1, true, false),
        (json!({"from_line": 6}), "", 0, true, false),
        // Only whole lines fit in the limit.
        (
            json!({"from_line": 1, "limit": 10}),
            "one\ntwo\r\n",
            2,
            false,
            false,
        ),
        (json!({"from_line": 1, "limit": 2}), "on", 1, false, true),
        // Only the line's end does not fit, so the line is not cut.
        (json!({"from_line": 1, "limit": 3}), "one", 1, false, false),
    ] {
        let got = read("a", fields.clone());
        assert_eq!(data(&got), wanted.as_bytes(), "{fields}");
        assert_eq!(
            (
                &got["lines"],
                &got["total_lines"],
                &got["eof"],
                &got["cut"],
                &got["hash"]
            ),
            (
                &json!(lines),
                &json!(5),
                &json!(eof),
                &json!(cut),
                &json!(hash_of(text))
            ),
            "{fields}"
        );
    }
    let got = read("long", json!({"from_line": 2, "max_lines": 1}));
    assert_eq!(data(&got), format!("{long}\n").as_bytes());
    assert_eq!((&got["total_lines"], &got["lines"]), (&json!(3), &json!(1)));
    let got = read("long", json!({"from_line": 2, "limit": 100}));
    assert_eq!((data(&got).len(), &got["cut"]), (100, &json!(true)));
    let got = read("empty", json!({"from_line": 1}));
    assert_eq!(
        (&got["total_lines"], &got["lines"], &got["eof"]),
        (&json!(0), &json!(0), &json!(true))
    );
    for mut fields in [
        json!({"from_line": -1}),
        json!({"from_line": 1, "offset": 1}),
        json!({"max_lines": 1}),
    ] {
        fields["path"] = json!("a");
        assert_eq!(host.code("bad", "read", fields), "bad_request");
    }
}

#[test]
fn a_write_does_not_go_through_a_linked_directory() {
    let mut host = Host::greeted();
    file(host.dir.path(), ".git/config", "kept\n");
    symlink(".git", host.path("docs")).unwrap();
    for (path, expect) in [
        ("docs/config", hash_of("kept\n")),
        ("docs/hooks/pre-commit", "absent".to_string()),
    ] {
        assert_eq!(
            host.code("w", "write", write(path, "x", &expect)),
            "not_a_file",
            "{path}"
        );
    }
    assert_eq!(content(&host.path(".git/config")), "kept\n");
    assert!(!host.path(".git/hooks").exists());
}

fn paths(found: &Value) -> Vec<&str> {
    found["files"]
        .as_array()
        .unwrap()
        .iter()
        .map(|one| one["path"].as_str().unwrap())
        .collect()
}

#[test]
fn a_search_finds_lines_and_says_what_it_left_out() {
    let mut host = Host::greeted();
    let tree = host.dir.path().to_path_buf();
    file(&tree, "a.go", "\u{feff}package a\r\nfunc Wanda() {}\n");
    file(&tree, "sub/b.txt", "wanda\nnothing\nWANDA again\n");
    file(&tree, ".git/config", "wanda\n");
    file(&tree, "binary", "wanda\0");
    file(&tree, "cr", "ret\r\r\nret\r\nret\r");
    file(&tree, "wide", &format!("wanda{}\n", "é".repeat(2000)));
    symlink("sub/b.txt", tree.join("link")).unwrap();

    let found = host.ok(
        "s",
        "search",
        json!({"pattern": "wanda", "ignore_case": true}),
    );
    assert_eq!(paths(&found), ["a.go", "sub/b.txt", "wide"]);
    assert_eq!(
        (&found["skipped"], &found["truncated"]),
        (&json!(1), &json!(false))
    );
    let sub = &found["files"][1];
    assert_eq!(sub["hash"], hash_of("wanda\nnothing\nWANDA again\n"));
    assert_eq!(sub["total_lines"], 3);
    assert_eq!(
        sub["matches"],
        json!([{"line": 1, "text": "wanda", "cut": false}, {"line": 3, "text": "WANDA again", "cut": false}])
    );
    let wide = &found["files"][2]["matches"][0];
    assert_eq!(wide["cut"], true);
    assert!(wide["text"].as_str().unwrap().len() <= 2000);
    // A line with a "\r" of its own is not given as whole.
    let found = host.ok("s", "search", json!({"pattern": "ret", "path": "cr"}));
    assert_eq!(
        found["files"][0]["matches"],
        json!([
            {"line": 1, "text": "ret\r", "cut": true},
            {"line": 2, "text": "ret", "cut": false},
            {"line": 3, "text": "ret\r", "cut": true}
        ])
    );
    for (fields, wanted) in [
        // The end of a line is not part of it.
        (json!({"pattern": "package a$"}), &["a.go"][..]),
        (json!({"pattern": "wanda", "path": "sub"}), &["sub/b.txt"]),
        (
            json!({"pattern": "nothing", "path": "sub/b.txt"}),
            &["sub/b.txt"],
        ),
        (
            json!({"pattern": "(?i)wanda", "glob": "*.txt"}),
            &["sub/b.txt"],
        ),
        (json!({"pattern": "wanda", "glob": "sub/*"}), &["sub/b.txt"]),
        // A byte order mark is not part of the first line.
        (json!({"pattern": "^package"}), &["a.go"]),
    ] {
        let found = host.ok("s", "search", fields.clone());
        assert_eq!(paths(&found), wanted, "{fields}");
    }
    let found = host.ok(
        "s",
        "search",
        json!({"pattern": "(?i)wanda", "max_matches": 2}),
    );
    assert_eq!(found["truncated"], true);
    assert_eq!(found["files"].as_array().unwrap().len(), 2);
    assert_eq!(found["files"][1]["matches"].as_array().unwrap().len(), 1);
    assert_eq!(found["files"][1]["total_lines"], 3);

    file(&tree, "deep/x/y/z.md", "wanda\n");
    for (glob, wanted) in [
        ("**/*.md", &["deep/x/y/z.md"][..]),
        ("deep/**", &["deep/x/y/z.md"]),
        ("deep/**/*.md", &["deep/x/y/z.md"]),
        ("**/y/**/*.go", &[]),
        ("**/*.txt", &["sub/b.txt"]),
        ("**/[w-y]/?.m[!e]", &[]),
        ("**/[^a]/?.m\\d", &["deep/x/y/z.md"]),
    ] {
        let found = host.ok("s", "search", json!({"pattern": "wanda", "glob": glob}));
        assert_eq!(paths(&found), wanted, "{glob}");
    }
    for (fields, count) in [
        // A file that is named is picked by the glob like any other.
        (
            json!({"pattern": "wanda", "path": "sub/b.txt", "glob": "*.go"}),
            0,
        ),
        (
            json!({"pattern": "wanda", "path": "sub/b.txt", "glob": "*.txt"}),
            1,
        ),
        // A named file is below no start: a glob meets its own name, as in Wanda.
        (
            json!({"pattern": "wanda", "path": "sub/b.txt", "glob": "sub/*.txt"}),
            0,
        ),
        (
            json!({"pattern": "wanda", "path": "sub/b.txt", "glob": "**/*.txt"}),
            1,
        ),
        // With a slash, a glob is taken from where the search starts.
        (
            json!({"pattern": "wanda", "path": "deep", "glob": "x/**"}),
            1,
        ),
    ] {
        let found = host.ok("s", "search", fields.clone());
        assert_eq!(paths(&found).len(), count, "{fields}");
    }
    for (fields, wanted) in [
        (json!({"pattern": "("}), "bad_request"),
        (json!({"pattern": ""}), "bad_request"),
        (json!({"pattern": "a", "glob": "["}), "bad_request"),
        (json!({"pattern": "a", "path": ".."}), "outside_tree"),
        (json!({"pattern": "a", "path": "/etc"}), "outside_tree"),
        (json!({"pattern": "a", "path": "gone"}), "not_found"),
        (json!({"pattern": "a", "max_matches": 10000}), "bad_request"),
    ] {
        assert_eq!(
            host.code("bad", "search", fields.clone()),
            wanted,
            "{fields}"
        );
    }
}

/// `\d`, `\w`, `\s` and `\b` are ASCII, as RE2 has them.
#[test]
fn a_searchs_perl_classes_are_ascii() {
    let mut host = Host::greeted();
    file(host.dir.path(), "a", "\u{661}\n7\né\ne\n");
    for (pattern, line) in [(r"^\d$", 2), (r"^[\w]$", 2), (r"\be\b", 4)] {
        let found = host.ok("s", "search", json!({"pattern": pattern}));
        assert_eq!(found["files"][0]["matches"][0]["line"], line, "{pattern}");
    }
}

#[test]
fn a_write_that_happened_is_answered_though_its_directory_is_not_synced() {
    let mut host = Host::greeted_with(|server| {
        server.sync_dir = |_| Err(std::io::Error::from_raw_os_error(libc::EINVAL));
    });
    let written = host.ok("w", "write", write("a", "new", "absent"));
    assert_eq!(written["hash"], hash_of("new"));
    assert_eq!(content(&host.path("a")), "new");
}

#[test]
fn a_replaced_file_keeps_its_mode_but_no_set_id_bit() {
    let mut host = Host::greeted();
    file(host.dir.path(), "a", "old");
    let path = host.path("a");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o7750)).unwrap();
    host.ok("w", "write", write("a", "new", &hash_of("old")));
    let mode = std::fs::metadata(&path).unwrap().permissions().mode();
    assert_eq!(mode & 0o7777, 0o1750);
}

#[test]
fn a_path_that_names_a_directory_is_not_written_as_a_file() {
    let mut host = Host::greeted();
    for path in ["dir/", "dir/."] {
        assert_eq!(
            host.code("w", "write", write(path, "", "absent")),
            "not_a_file",
            "{path}"
        );
    }
    assert!(!host.path("dir").exists(), "something was made");
    // A stat takes no limit, not even an empty one.
    assert_eq!(
        host.code("s", "stat", json!({"path": ".", "limit": 0})),
        "bad_request"
    );
}

/// Go told a refusal to leave the tree by its text, which a path could hold. Here the kernel's
/// error number says it, and a link to itself is an internal error whatever it is called.
#[test]
fn a_path_is_not_taken_for_the_reason_it_failed() {
    let mut host = Host::greeted();
    symlink("path escapes", host.path("path escapes")).unwrap();
    assert_eq!(
        host.code("r", "read", json!({"path": "path escapes"})),
        "internal"
    );
}

#[test]
fn a_list_that_is_cut_gives_the_first_names() {
    let mut host = Host::greeted();
    for at in 0..200 {
        file(host.dir.path(), &format!("f{at:03}"), "");
    }
    let listed = host.ok("l", "list", json!({"path": ".", "limit": 3}));
    assert_eq!(names(&listed), ["f000", "f001", "f002"]);
    assert_eq!(listed["truncated"], true);
}

#[test]
fn a_name_that_is_not_utf8_is_left_out_and_counted() {
    let mut host = Host::greeted();
    let tree = host.dir.path().to_path_buf();
    file(&tree, "good", "wanda\n");
    std::fs::write(tree.join(OsStr::from_bytes(b"bad\xff")), "wanda\n").unwrap();
    let directory = tree.join(OsStr::from_bytes(b"dir\xff"));
    std::fs::create_dir(&directory).unwrap();
    std::fs::write(directory.join("inside"), "wanda\n").unwrap();

    let listed = host.ok("l", "list", json!({"path": "."}));
    assert_eq!(names(&listed), ["good"]);
    assert_eq!(
        (&listed["skipped"], &listed["truncated"]),
        (&json!(2), &json!(false))
    );
    let found = host.ok("s", "search", json!({"pattern": "wanda"}));
    assert_eq!(paths(&found), ["good"]);
    assert_eq!(found["skipped"], 2);
}

#[test]
fn a_search_of_a_git_directory_looks_in_it() {
    let mut host = Host::greeted();
    let tree = host.dir.path().to_path_buf();
    file(&tree, ".git/config", "wanda\n");
    file(&tree, ".git/modules/sub/.git/config", "wanda\n");
    file(&tree, ".git/modules/sub/config", "wanda\n");

    let found = host.ok("s", "search", json!({"pattern": "wanda", "path": ".git"}));
    assert_eq!(paths(&found), [".git/config", ".git/modules/sub/config"]);
    // A path inside ".git" is searched too.
    let found = host.ok(
        "t",
        "search",
        json!({"pattern": "wanda", "path": ".git/modules"}),
    );
    assert_eq!(paths(&found), [".git/modules/sub/config"]);
}

#[test]
fn a_search_passes_only_so_many_entries() {
    // The tree's root, "a" and "b".
    let mut host = Host::greeted_with(|server| server.max_search_entries = 3);
    file(host.dir.path(), "a", "wanda\n");
    file(host.dir.path(), "b", "wanda\n");

    let found = host.ok("s", "search", json!({"pattern": "wanda", "glob": ""}));
    assert_eq!(
        (paths(&found).len(), &found["truncated"]),
        (2, &json!(false))
    );
    // Files that the glob does not take count too.
    file(host.dir.path(), "c", "wanda\n");
    let found = host.ok("s", "search", json!({"pattern": "wanda", "glob": "*.none"}));
    assert_eq!(
        (paths(&found).len(), &found["truncated"]),
        (0, &json!(true))
    );
}

#[test]
fn staging_files_that_were_left_are_swept() {
    let dir = TempDir::new();
    let left = format!(".cosmo-{}.tmp", "0a".repeat(12));
    file(dir.path(), &left, "half");
    file(dir.path(), &format!("sub/{left}"), "half");
    file(dir.path(), ".cosmo-notes.tmp", "the user's own");
    Server::new(dir.path(), TOKEN).unwrap();
    assert!(!dir.path().join(&left).exists());
    assert!(!dir.path().join("sub").join(&left).exists());
    assert!(dir.path().join(".cosmo-notes.tmp").exists());
}

#[test]
fn a_write_stays_in_the_directory_that_it_opened() {
    use std::os::fd::AsFd;
    let tree = TempDir::new();
    std::fs::create_dir(tree.path().join("docs")).unwrap();
    std::fs::create_dir(tree.path().join(".git")).unwrap();
    let server = Server::new(tree.path(), TOKEN).unwrap();
    let directory = server.parent("docs").unwrap();

    // What a command can do between the check of the path and the write.
    std::fs::rename(tree.path().join("docs"), tree.path().join("moved")).unwrap();
    symlink(".git", tree.path().join("docs")).unwrap();
    let (_file, _staged) = stage(directory.as_fd(), b"x").unwrap();
    assert_eq!(
        std::fs::read_dir(tree.path().join("moved"))
            .unwrap()
            .count(),
        1,
        "not written where the directory went"
    );
    assert!(server.parent("docs").is_err(), "a link was followed");
}

#[test]
fn a_search_and_the_sweep_stop_at_a_depth_and_say_so() {
    let mut host = Host::greeted();
    nest(host.dir.path(), 3000);
    file(host.dir.path(), "z", "wanda\n");
    let found = host.ok("s", "search", json!({"pattern": "wanda"}));
    assert_eq!(
        paths(&found),
        ["z"],
        "the rest of the tree is still searched"
    );
    assert_eq!(found["truncated"], true);
    // The start of a server sweeps the whole of the tree.
    Server::new(host.dir.path(), TOKEN).unwrap();
}

/// A class inside a class is their union, and `\b` has no place in one, as in RE2.
#[test]
fn a_searchs_perl_classes_keep_their_meaning_inside_a_class() {
    let mut host = Host::greeted();
    file(host.dir.path(), "a", "7\n x\n");
    for (pattern, lines) in [
        (r"^[\d]$", vec![1]),
        (r"[\D]", vec![2]),
        (r"[\S]", vec![1, 2]),
        (r"[^\w]", vec![2]),
        (r"[^\D]", vec![1]),
    ] {
        let found = host.ok("s", "search", json!({"pattern": pattern}));
        let got: Vec<u64> = found["files"][0]["matches"]
            .as_array()
            .unwrap()
            .iter()
            .map(|one| one["line"].as_u64().unwrap())
            .collect();
        assert_eq!(got, lines, "{pattern}");
    }
    for pattern in [r"[\b]", r"[\B]"] {
        let code = host.code("b", "search", json!({"pattern": pattern}));
        assert_eq!(code, "bad_request", "{pattern}");
    }
}
