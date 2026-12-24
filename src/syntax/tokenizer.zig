//! Source code in tokens for coloring: comments, strings, numbers, keywords, functions,
//! types, attributes and preprocessor lines, by a small table per language. It reads like a
//! person scanning code, not a compiler: no grammar, so it is fast and never fails.

const std = @import("std");

pub const Kind = enum { plain, keyword, string, number, comment, function, type, attribute, preprocessor };

/// `code[start..end]` is a `kind`. Plain text between tokens has none.
pub const Token = struct { start: u32, end: u32, kind: Kind };

pub const Language = struct {
    name: []const u8,
    keywords: []const []const u8 = &.{},
    /// Starts a comment to the end of the line.
    line_comment: []const u8 = "//",
    /// Where `#` starts a comment: anywhere as in Python, or only at the start of a word as in
    /// shells, where `page.html#part` is one word.
    hash_comment: enum { none, anywhere, at_word } = .none,
    block_comment: ?[2][]const u8 = .{ "/*", "*/" },
    /// `#include` and other lines starting with `#` are preprocessor lines.
    preprocessor: bool = false,
    /// '…' is a string, not only a character.
    single_strings: bool = true,
    /// `…` strings, which may span lines.
    backtick_strings: bool = false,
    /// `[[nodiscard]]` attributes.
    attributes: bool = false,
    /// Words starting with a capital are types.
    capital_types: bool = true,
    /// Names after `::` are types, as is `std`.
    scopes: bool = false,
    /// Letters right after a string are part of it: C++'s `"…"sv` and `"…"s`.
    string_suffixes: bool = false,
    /// `"""` and `'''` open strings that may span lines.
    triple_strings: bool = false,
    /// Starts a string to the end of the line: Zig's `\\\\`.
    line_string: []const u8 = "",
};

fn words(comptime s: []const u8) []const []const u8 {
    @setEvalBranchQuota(100_000);
    comptime var list: []const []const u8 = &.{};
    comptime var it = std.mem.tokenizeScalar(u8, s, ' ');
    inline while (comptime it.next()) |w| list = list ++ .{w};
    const sorted = comptime blk: {
        var a: [list.len][]const u8 = list[0..list.len].*;
        std.mem.sort([]const u8, &a, {}, lessThan);
        break :blk a;
    };
    return &sorted;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

pub const cpp: Language = .{
    .name = "cpp",
    .keywords = words("alignas alignof and asm auto bitand bitor bool break case catch char char8_t char16_t char32_t class co_await co_return co_yield concept const consteval constexpr constinit const_cast continue decltype default delete do double dynamic_cast else enum explicit export extern false float for friend goto if import inline int long module mutable namespace new noexcept not nullptr operator or private protected public register reinterpret_cast requires return short signed sizeof static static_assert static_cast struct switch template this thread_local throw true try typedef typeid typename union unsigned using virtual void volatile while xor final override size_t"),
    .preprocessor = true,
    .single_strings = false,
    .attributes = true,
    .scopes = true,
    .string_suffixes = true,
};
pub const python: Language = .{
    .name = "python",
    .keywords = words("False None True and as assert async await break class continue def del elif else except finally for from global if import in is lambda nonlocal not or pass raise return try while with yield match case self"),
    .line_comment = "",
    .hash_comment = .anywhere,
    .block_comment = null,
    .triple_strings = true,
};
pub const javascript: Language = .{
    .name = "javascript",
    .keywords = words("async await break case catch class const continue debugger default delete do else export extends false finally for function if import in instanceof let new null return super switch this throw true try typeof undefined var void while with yield interface type enum implements readonly as from of"),
    .backtick_strings = true,
};
pub const go: Language = .{
    .name = "go",
    .keywords = words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var nil true false"),
    .single_strings = false,
    .backtick_strings = true,
};
pub const rust: Language = .{
    .name = "rust",
    .keywords = words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
    .single_strings = false,
    .scopes = true,
};
pub const zig: Language = .{
    .name = "zig",
    .keywords = words("addrspace align allowzero and anyframe anytype asm break callconv catch comptime const continue defer else enum errdefer error export extern false fn for if inline linksection noalias noinline nosuspend null opaque or orelse packed pub resume return struct suspend switch test threadlocal true try undefined union unreachable usingnamespace var volatile while"),
    .block_comment = null,
    .single_strings = false,
    .line_string = "\\\\",
};
pub const json: Language = .{
    .name = "json",
    .keywords = words("true false null"),
    .line_comment = "",
    .block_comment = null,
    .capital_types = false,
};
pub const shell: Language = .{
    .name = "shell",
    .keywords = words("if then else elif fi for while until do done case esac function in return export local readonly"),
    .line_comment = "",
    .hash_comment = .at_word,
    .block_comment = null,
    .capital_types = false,
};
pub const yaml: Language = .{
    .name = "yaml",
    .keywords = words("true false null yes no on off"),
    .line_comment = "",
    .hash_comment = .at_word,
    .block_comment = null,
    .capital_types = false,
};

const aliases = [_]struct { []const u8, *const Language }{
    .{ "cpp", &cpp },        .{ "c++", &cpp },               .{ "c", &cpp },         .{ "cxx", &cpp },               .{ "cc", &cpp },
    .{ "hpp", &cpp },        .{ "h", &cpp },                 .{ "cppm", &cpp },      .{ "py", &python },             .{ "python", &python },
    .{ "js", &javascript },  .{ "javascript", &javascript }, .{ "ts", &javascript }, .{ "typescript", &javascript }, .{ "jsx", &javascript },
    .{ "tsx", &javascript }, .{ "go", &go },                 .{ "golang", &go },     .{ "rs", &rust },               .{ "rust", &rust },
    .{ "zig", &zig },        .{ "json", &json },             .{ "sh", &shell },      .{ "bash", &shell },            .{ "shell", &shell },
    .{ "zsh", &shell },      .{ "yaml", &yaml },             .{ "yml", &yaml },
};

/// The language a fence or file names (`cpp`, `c++`, `py`), case aside; null for plain text.
pub fn languageFor(name: []const u8) ?*const Language {
    var buf: [16]u8 = undefined;
    if (name.len > buf.len) return null;
    const lower = std.ascii.lowerString(&buf, std.mem.trim(u8, name, " "));
    for (aliases) |a| if (std.mem.eql(u8, a[0], lower)) return a[1];
    return null;
}

/// Appends `code`'s tokens in order. With no language, nothing is a token.
pub fn tokenize(gpa: std.mem.Allocator, lang: ?*const Language, code: []const u8, out: *std.ArrayList(Token)) error{OutOfMemory}!void {
    const l = lang orelse return;
    var i: usize = 0;
    var line_start = true;
    while (i < code.len) {
        const ch = code[i];
        const start = i;
        if (ch == '\n') {
            line_start = true;
            i += 1;
            continue;
        }
        if (ch == ' ' or ch == '\t' or ch == '\r') {
            i += 1;
            continue;
        }
        const at_line_start = line_start;
        line_start = false;
        if ((l.line_comment.len > 0 and std.mem.startsWith(u8, code[i..], l.line_comment)) or (ch == '#' and hashComments(l, code, i))) {
            i = lineEnd(code, i);
            try add(gpa, out, start, i, .comment);
            continue;
        }
        if (l.line_string.len > 0 and std.mem.startsWith(u8, code[i..], l.line_string)) {
            i = lineEnd(code, i);
            try add(gpa, out, start, i, .string);
            continue;
        }
        if (l.block_comment) |bc| if (bc[0].len > 0 and std.mem.startsWith(u8, code[i..], bc[0])) {
            i = if (std.mem.indexOfPos(u8, code, i + bc[0].len, bc[1])) |e| e + bc[1].len else code.len;
            try add(gpa, out, start, i, .comment);
            continue;
        };
        if (try quoted(gpa, l, code, &i, out, at_line_start)) continue;
        try bare(gpa, l, code, &i, out);
    }
}

fn add(gpa: std.mem.Allocator, out: *std.ArrayList(Token), start: usize, end: usize, kind: Kind) error{OutOfMemory}!void {
    if (end > start) try out.append(gpa, .{ .start = @intCast(start), .end = @intCast(end), .kind = kind });
}

fn lineEnd(code: []const u8, i: usize) usize {
    return std.mem.indexOfScalarPos(u8, code, i, '\n') orelse code.len;
}

/// Strings, attributes and preprocessor lines; true when one was there.
fn quoted(gpa: std.mem.Allocator, l: *const Language, code: []const u8, i: *usize, out: *std.ArrayList(Token), at_line_start: bool) error{OutOfMemory}!bool {
    const start = i.*;
    const ch = code[start];
    if (ch == '"' or (ch == '\'' and l.single_strings) or (ch == '`' and l.backtick_strings)) {
        const triple = l.triple_strings and ch != '`' and std.mem.startsWith(u8, code[start..], &.{ ch, ch, ch });
        const width: usize = if (triple) 3 else 1;
        var j = start + width;
        const closed = while (j < code.len) : (j += 1) {
            if (code[j] == '\\') {
                j += 1;
            } else if (code[j] == ch and (!triple or std.mem.startsWith(u8, code[j..], &.{ ch, ch, ch }))) {
                break true;
            } else if (code[j] == '\n' and ch != '`' and !triple) break false;
        } else false;
        // One left open ends with its line, which is not part of it.
        j = @min(code.len, if (closed) j + width else j);
        if (closed and l.string_suffixes) while (j < code.len and std.ascii.isAlphabetic(code[j])) {
            j += 1;
        };
        i.* = j;
        try add(gpa, out, start, j, .string);
        return true;
    }
    if (ch == '\'' and !l.single_strings) {
        // A character literal, or a Rust lifetime, which stays plain.
        var j = start + 1;
        if (j < code.len and code[j] == '\\') {
            // `\n`, `\x41` or `\u{1F600}`.
            j += 2;
            while (j < code.len and j - start < 14 and (std.ascii.isHex(code[j]) or code[j] == '{' or code[j] == '}')) j += 1;
        } else {
            j += 1;
            while (j < code.len and (code[j] & 0xC0) == 0x80) j += 1;
        }
        if (j < code.len and code[j] == '\'') {
            i.* = j + 1;
            try add(gpa, out, start, j + 1, .string);
            return true;
        }
        return false;
    }
    if (l.attributes and std.mem.startsWith(u8, code[start..], "[[")) {
        // One that does not close on its line is something else: an index by a lambda.
        const end = start + 2 + (std.mem.indexOf(u8, code[start..lineEnd(code, start)], "]]") orelse return false);
        i.* = end;
        try add(gpa, out, start, end, .attribute);
        return true;
    }
    if (l.preprocessor and at_line_start and ch == '#') {
        var j = start + 1;
        while (j < code.len and (code[j] == ' ' or code[j] == '\t')) j += 1;
        while (j < code.len and std.ascii.isAlphanumeric(code[j])) j += 1;
        i.* = j;
        try add(gpa, out, start, j, .preprocessor);
        return true;
    }
    return false;
}

/// Numbers, names, and anything else one character at a time.
fn bare(gpa: std.mem.Allocator, l: *const Language, code: []const u8, i: *usize, out: *std.ArrayList(Token)) error{OutOfMemory}!void {
    const start = i.*;
    const ch = code[start];
    if (std.ascii.isDigit(ch)) {
        var j = start + 1;
        // `pair.0` and `v0.1.0`: a part of what is before the dot.
        if (start >= 2 and code[start - 1] == '.' and (isWord(code[start - 2]) or code[start - 2] == ')' or code[start - 2] == ']')) {
            while (j < code.len and (isWord(code[j]) or (code[j] == '.' and j + 1 < code.len and std.ascii.isDigit(code[j + 1])))) j += 1;
            i.* = j;
            return;
        }
        while (j < code.len) : (j += 1) switch (code[j]) {
            // `0..n` is a range from 0.
            '.' => if (j + 1 < code.len and code[j + 1] == '.') break,
            // C++'s `2'000`, but not the string after a number.
            '\'' => if (l.single_strings or j + 1 >= code.len or !std.ascii.isAlphanumeric(code[j + 1])) break,
            // `1e-9`, but not `0xe-1`.
            '+', '-' => if ((code[j - 1] | 0x20) != 'e' or (code[start] == '0' and start + 1 < j and (code[start + 1] | 0x20) == 'x')) break,
            else => |c| if (!std.ascii.isAlphanumeric(c) and c != '_') break,
        };
        i.* = j;
        return add(gpa, out, start, j, .number);
    }
    if (std.ascii.isAlphabetic(ch) or ch == '_' or ch == '@') {
        var j = start + 1;
        while (j < code.len and (std.ascii.isAlphanumeric(code[j]) or code[j] == '_')) j += 1;
        i.* = j;
        const w = code[start..j];
        if (isKeyword(l, w)) return add(gpa, out, start, j, .keyword);
        var k = j;
        while (k < code.len and (code[k] == ' ' or code[k] == '\t')) k += 1;
        if (k < code.len and code[k] == '(') return add(gpa, out, start, j, .function);
        const scoped = l.scopes and (std.mem.eql(u8, w, "std") or start >= 2 and code[start - 1] == ':' and code[start - 2] == ':');
        if ((l.capital_types and std.ascii.isUpper(w[0])) or scoped) return add(gpa, out, start, j, .type);
        return;
    }
    // A whole UTF-8 sequence, so tokens never split one.
    var j = start + 1;
    while (j < code.len and (code[j] & 0xC0) == 0x80) j += 1;
    i.* = j;
}

fn isWord(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_';
}

fn isKeyword(l: *const Language, w: []const u8) bool {
    var lo: usize = 0;
    var hi: usize = l.keywords.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        switch (std.mem.order(u8, l.keywords[mid], w)) {
            .eq => return true,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return false;
}

const testing = std.testing;

fn kinds(lang: ?*const Language, code: []const u8) ![]const u8 {
    var toks: std.ArrayList(Token) = .empty;
    defer toks.deinit(testing.allocator);
    try tokenize(testing.allocator, lang, code, &toks);
    var out: std.ArrayList(u8) = .empty;
    for (toks.items) |t| {
        try out.print(testing.allocator, "{s}:{s} ", .{ @tagName(t.kind), code[t.start..t.end] });
    }
    return out.toOwnedSlice(testing.allocator);
}

fn hashComments(l: *const Language, code: []const u8, at: usize) bool {
    return switch (l.hash_comment) {
        .none => false,
        .anywhere => true,
        .at_word => at == 0 or std.ascii.isWhitespace(code[at - 1]),
    };
}

test "C++: preprocessor, keywords, functions, types, strings, numbers, comments, attributes" {
    const got = try kinds(languageFor("C++"),
        \\#include <vector>
        \\[[nodiscard]] int area(std::size_t w) { return w * 2'000; } // twice
        \\/* a
        \\block */ auto s = "hi\"x"sv; char c = 'a';
    );
    defer testing.allocator.free(got);
    try testing.expectEqualStrings("preprocessor:#include attribute:[[nodiscard]] keyword:int function:area type:std keyword:size_t keyword:return number:2'000 comment:// twice comment:/* a\nblock */ keyword:auto string:\"hi\\\"x\"sv keyword:char string:'a' ", got);
}

test "Python comments, Zig keywords, and no tokens without a language" {
    const py = try kinds(languageFor("py"), "def f(x): # note\n    return 'ok' if x else None");
    defer testing.allocator.free(py);
    try testing.expectEqualStrings("keyword:def function:f comment:# note keyword:return string:'ok' keyword:if keyword:else keyword:None ", py);
    const z = try kinds(languageFor("zig"), "const x: u8 = @intCast(y); // ok");
    defer testing.allocator.free(z);
    try testing.expectEqualStrings("keyword:const function:@intCast comment:// ok ", z);
    try testing.expectEqual(@as(?*const Language, null), languageFor("text"));
    const none = try kinds(null, "int x;");
    defer testing.allocator.free(none);
    try testing.expectEqualStrings("", none);
}

test "each language keeps its own rules, and nothing left open runs on" {
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "zig", "for (0..n) |i| a[i] = '\\x41';", "keyword:for number:0 string:'\\x41' " },
        .{ "zig", "const s =\n    \\\\it's \"raw\"\n;", "keyword:const string:\\\\it's \"raw\" " },
        .{ "rust", "let c = '\\u{1F600}'; std::fmt", "keyword:let string:'\\u{1F600}' type:std type:fmt " },
        .{ "py", "std = \"a\"if x", "string:\"a\" keyword:if " },
        .{ "py", "\"\"\"doc\n'quoted' \"\"\"\nx = 1e-9", "string:\"\"\"doc\n'quoted' \"\"\" number:1e-9 " },
        .{ "cpp", "char* s = \"open\n#include <a>", "keyword:char string:\"open preprocessor:#include " },
        .{ "cpp", "a[[&] { return 1; }()];", "keyword:return number:1 " },
        .{ "cpp", "x = 0xe-1;", "number:0xe number:1 " },
        .{ "sh", "# get\nzig fetch git+https://x.y/z#main # pinned", "comment:# get comment:# pinned " },
        .{ "sh", "git tag v0.1.0 && sleep 1.5", "number:1.5 " },
        .{ "rust", "pair.0.g() + f(x).1 + 2.5 + 0..3", "function:g function:f number:2.5 number:0 number:3 " },
        .{ "yaml", "a: b#c\nd: e\t# f", "comment:# f " },
        .{ "py", "x = y#z", "comment:#z " },
    };
    for (cases) |c| {
        const got = try kinds(languageFor(c[0]), c[1]);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(c[2], got);
    }
    const odd: Language = .{ .name = "odd", .block_comment = .{ "", "" } };
    const none = try kinds(&odd, "a b");
    defer testing.allocator.free(none);
    try testing.expectEqualStrings("", none);
}
