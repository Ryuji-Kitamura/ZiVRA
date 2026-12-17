//! UTF-8 text helpers and environment variables of the Studio overlay (moved from `src/ui/studio_overlay.zig`
//! in refactor step G11).

const std = @import("std");
const builtin = @import("builtin");
const glyph_atlas = @import("font").glyph_atlas;


/// Byte length of `bytes` without its last UTF-8 code point.
pub fn utf8LenWithoutLastCodepoint(bytes: []const u8) usize {
    if (bytes.len == 0) return 0;
    var len = bytes.len - 1;
    while (len > 0 and (bytes[len] & 0xC0) == 0x80) len -= 1;
    return len;
}

/// Whether every line of `text` is at most `max_w` wide (`\n` starts a line,
/// `\r` is skipped, as in `measureUtf8`). At scale 1.0 the whole text is
/// measured, as before 008, so the 1.0 atlas and UVs stay the same
/// (SC-008-5). At other scales it stops at the first glyph past `max_w`,
/// so hidden glyphs of a long name do not fill the larger scaled atlas.
pub fn fitsWithin(
    atlas: *glyph_atlas.GlyphAtlas,
    text: []const u8,
    px_size: u16,
    tabular_nums: bool,
    max_w: f32,
    scale: f32,
) !bool {
    if (scale == 1.0) return (try atlas.measureUtf8(text, px_size, tabular_nums)).width <= max_w;
    var line_w: f32 = 0.0;
    var idx: usize = 0;
    while (idx < text.len) {
        const cp = nextUtf8Codepoint(text, &idx);
        if (cp == '\n') {
            line_w = 0.0;
            continue;
        }
        if (cp == '\r') continue;
        line_w += (try atlas.getOrRasterize(cp, px_size, tabular_nums)).advance_px;
        if (line_w > max_w) return false;
    }
    return true;
}

pub fn nextUtf8Codepoint(text: []const u8, idx: *usize) u21 {
    const start = idx.*;
    const seq_len = std.unicode.utf8ByteSequenceLength(text[start]) catch {
        idx.* += 1;
        return std.unicode.replacement_character;
    };
    if (start + seq_len > text.len) {
        idx.* = text.len;
        return std.unicode.replacement_character;
    }
    const cp: u21 = switch (seq_len) {
        1 => text[start],
        2 => std.unicode.utf8Decode2(text[start..][0..2].*) catch {
            idx.* += 1;
            return std.unicode.replacement_character;
        },
        3 => std.unicode.utf8Decode3(text[start..][0..3].*) catch {
            idx.* += 1;
            return std.unicode.replacement_character;
        },
        4 => std.unicode.utf8Decode4(text[start..][0..4].*) catch {
            idx.* += 1;
            return std.unicode.replacement_character;
        },
        else => unreachable,
    };
    idx.* += seq_len;
    return cp;
}
