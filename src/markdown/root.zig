//! Markdown parsed into a document of blocks and styled spans.
const document_file = @import("document.zig");

pub const Document = document_file.Document;
pub const Block = document_file.Block;
pub const Heading = document_file.Heading;
pub const Code = document_file.Code;
pub const Quote = document_file.Quote;
pub const Callout = document_file.Callout;
pub const List = document_file.List;
pub const Item = document_file.Item;
pub const Table = document_file.Table;
pub const Align = document_file.Align;
pub const Row = document_file.Row;
pub const Span = document_file.Span;
pub const Link = document_file.Link;
pub const Image = document_file.Image;
pub const Options = document_file.Options;
pub const Error = document_file.Error;
pub const parse = document_file.parse;

test {
    _ = document_file;
}
