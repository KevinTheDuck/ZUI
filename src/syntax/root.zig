//! Source code in tokens for coloring, by a small table per language.
const tokenizer_file = @import("tokenizer.zig");

pub const Kind = tokenizer_file.Kind;
pub const Token = tokenizer_file.Token;
pub const Language = tokenizer_file.Language;
pub const cpp = tokenizer_file.cpp;
pub const python = tokenizer_file.python;
pub const javascript = tokenizer_file.javascript;
pub const go = tokenizer_file.go;
pub const rust = tokenizer_file.rust;
pub const zig = tokenizer_file.zig;
pub const json = tokenizer_file.json;
pub const shell = tokenizer_file.shell;
pub const yaml = tokenizer_file.yaml;
pub const languageFor = tokenizer_file.languageFor;
pub const tokenize = tokenizer_file.tokenize;

test {
    _ = tokenizer_file;
}
