//! Help topics of the "?" buttons and their texts (`011-ui-redesign`,
//! `data-model.md` 5.1, `contracts/help-texts.md`, FR-021〜FR-024).
//! Pure: depends only on `std`.
//!
//! - `HelpTopic`: one value per "?" (28, in the order of
//!   `contracts/help-texts.md` 2), then the two panel headings of `013`
//!   (`013` data-model 2).
//! - `title`: heading (the part's name).
//! - `body`: text, 120 characters or fewer.
//!
//! The texts are those of `contracts/help-texts.md` 2; change the contract
//! first.

const std = @import("std");

/// Where a "?" is attached (`contracts/help-texts.md` 2).
pub const HelpTopic = enum {
    // 2.1 Export modal (11).
    export_output_type,
    export_motion,
    export_size,
    export_png_compression,
    export_jpg_quality,
    export_svg_mode,
    export_loop_count,
    export_codec,
    export_crf,
    export_speed_preset,
    export_overlays,
    // 2.2 Right panel (5).
    representation,
    point_size,
    line_width,
    slice,
    colormap,
    // 2.3 Left panel (9).
    color_mode,
    opacity,
    x_offset,
    layer_mode,
    color_scale,
    apply_common_variable,
    comparison_table,
    time_variable,
    find_time_candidates,
    // 2.4 Others (3).
    background_theme,
    picker_open_folder,
    playback_fps,
    // `013` (FR-017): the heading of each side panel (2).
    left_panel,
    right_panel,
};

/// Every topic, in the order of `contracts/help-texts.md` 2.
pub const all_topics = std.enums.values(HelpTopic);

/// Heading of `topic`: the part's name (`contracts/help-texts.md` 1).
pub fn title(topic: HelpTopic) []const u8 {
    return switch (topic) {
        .export_output_type => "出力タイプ＆形式",
        .export_motion => "動き",
        .export_size => "大きさ",
        .export_png_compression => "PNG（静止画の形式）の圧縮",
        .export_jpg_quality => "JPG（静止画の形式）の画質",
        .export_svg_mode => "SVG（図形で書く画像の形式）の書き方",
        .export_loop_count => "ループ回数",
        .export_codec => "コーデック",
        .export_crf => "動画の画質の値（CRF）",
        .export_speed_preset => "速度プリセット",
        .export_overlays => "オーバーレイ表示",
        .representation => "表示モード",
        .point_size => "点の大きさ",
        .line_width => "線幅",
        .slice => "断面",
        .colormap => "カラーマップ",
        .color_mode => "カラー",
        .opacity => "不透明度",
        .x_offset => "横（X 軸の方向）のずらし",
        .layer_mode => "比較モード",
        .color_scale => "カラー範囲",
        .apply_common_variable => "共通の変数を適用",
        .comparison_table => "比較サマリ",
        .time_variable => "時間変数",
        .find_time_candidates => "時間の候補を探す",
        .background_theme => "テーマ",
        .picker_open_folder => "このフォルダを開く",
        .playback_fps => "再生の速さ（fps）",
        .left_panel => "データ・レイヤー",
        .right_panel => "インスペクタ・解析",
    };
}

/// Text of `topic` (`contracts/help-texts.md` 2).
pub fn body(topic: HelpTopic) []const u8 {
    return switch (topic) {
        .export_output_type => "書き出すファイルの種類です。静止画の形式（PNG・JPG・PPM・SVG）、アニメーションの形式（APNG・GIF・アニメSVG・連番PNG）、動画の形式（MP4・WebM・MKV）から選びます。",
        .export_motion => "時系列はステップを順に進めて、ターンテーブルは視点を一周回して、断面スイープは断面の位置を端から端まで動かして、動く画像や動画を作ります。",
        .export_size => "書き出す画像の幅と高さです。「3D 表示の大きさ」は、今の 3D 表示と同じ大きさで書き出します。ほかの大きさは画面の大きさによりません。",
        .export_png_compression => "高圧縮ほどファイルが小さくなり、書き出しに時間がかかります。無圧縮はいちばん速く、ファイルが大きくなります。どれも画質は変わりません。",
        .export_jpg_quality => "JPG（写真向けの静止画の形式）の画質です。数字が大きい\u{2060}ほど画質が良くなり、ファイルが大きくなります。",
        .export_svg_mode => "SVG（図形で書く画像の形式）の書き方です。ベクターは面も図形で書き、拡大しても粗くなりません。ハイブリッドは面を画像にしてファイルを軽くします。自動はデータの大きさで選びます。",
        .export_loop_count => "動く画像を何回くり返すかです。0 はずっとくり返します。",
        .export_codec => "動画の圧縮の方式（コーデック）です。H.264 は多くの環境で再生できます。H.265・VP9・AV1 は同じ画質でファイルが小さくなりますが、書き出しに時間がかかります。",
        .export_crf => "動画の画質の値（CRF）です。数字が小さい\u{2060}ほど画質が良くなり、ファイルが大きくなります。",
        .export_speed_preset => "圧縮にかける時間です。速い（fast）は早く書き出せますが、ファイルが大きくなります。遅い（slow）は時間をかけてファイルを小さくします。中（medium）はその間です。",
        .export_overlays => "書き出す画像に、カラーバー・方位ギズモ・情報と時刻を重ねて描くかを選びます。画面の表示とは別に決められます。",
        .representation => "面は面を塗り、線は辺だけ、点は頂点だけを描きます。自動はデータの種類に合わせて選びます。",
        .point_size => "点で描くときの点の大きさです。書き出す画像にも同じ大きさで描きます。",
        .line_width => "線で描くときの線の太さです。画像の処理装置（GPU）によっては、1 より太く描けません。",
        .slice => "選んだ軸に垂直な面で切った断面を描きます。位置は、見えているデータ全体の範囲の端を 0%、反対の端を 100% と\u{2060}して決めます。",
        .colormap => "選んだ変数の値を色で表します。左が最小値、右が最大値で、表示しているステップの値から決めます。カラー範囲が共通のときは、見えているレイヤー全体の値から決めます。",
        .color_mode => "スカラーは変数の値で色を付けます。単色はレイヤーの識別色で塗り、ほかのレイヤーと見分けやすくします。",
        .opacity => "レイヤーをどれだけ透かすかです。重ねたレイヤーの内側を見たいときに下げます。",
        .x_offset => "レイヤーを横（X 軸の方向）に動かして、重ならないように並べます。データの値は変わりません。",
        .layer_mode => "重ね合わせは同じ空間にレイヤーを重ねます。並べて\u{2060}比較は画面をレイヤーごとに分けて並べ、視点を共有します。",
        .color_scale => "共通は全レイヤーに同じ値の範囲で色を付け、値を比べやすくします。個別はレイヤーごとにそれぞれの範囲で色を付けます。",
        .apply_common_variable => "今の変数と同じ名前の変数を、ほかのレイヤーでも選びます。",
        .comparison_table => "レイヤーごとの名前・ステップ・値の範囲を、3D 表示の右上の比較サマリに出します。",
        .time_variable => "時刻と\u{2060}して使う変数です。選ぶと、タイムラインのステップの並びと時刻の表示が、その変数に合わせて変わります。",
        .find_time_candidates => "データの中から、時刻と\u{2060}して使えそうな変数を探して一覧に出します。",
        .background_theme => "背景の色を、ダーク・ライトの切り\u{2060}替えに合わせて変えます。黒・白などを選ぶと、テーマを変えても背景はそのままです。",
        .picker_open_folder => "フォルダの中の読めるファイルを、名前の順に並べて 1 つの時系列と\u{2060}して開きます。",
        .playback_fps => "再生の速さです。1 秒あたりに進むステップの数（fps）で表します。アニメーションや動画を書き出すときの 1 秒あたりのコマ数にも、この値を使います。",
        .left_panel => "開くデータとレイヤーを選び、比較の仕方を決めます。行を押すと、そのレイヤーを右のパネルで設定できます。項目にマウスを重ねると説明が出ます。",
        .right_panel => "選んでいるレイヤーの表示モード・変数・カラー・不透明度と、点と線・断面・比較サマリを設定します。項目にマウスを重ねると説明が出ます。",
    };
}

test "help_texts declarations compile with 28 topics" {
    try std.testing.expectEqual(@as(usize, 28), all_topics.len - 2);
    for (all_topics) |topic| {
        _ = title(topic);
        _ = body(topic);
    }
}

// T025 (`011-ui-redesign`): FR-021・FR-022・FR-023, SC-011-4,
// `contracts/help-texts.md` 1・2.

/// Longest text in characters (full-width and half-width count as one).
const max_body_chars = 120;

/// Latin / digit words allowed in headings and texts
/// (`contracts/help-texts.md` 1). Plain numbers and `%` are allowed too.
const allowed_words = [_][]const u8{
    "PNG", "JPG",  "PPM",   "SVG",   "GIF",  "APNG", "MP4", "WebM", "MKV", "H.264", "H.265",
    "VP9", "AV1",  "GPU",   "X",     "3D",   "fps",  "CRF", "fast", "medium", "slow",
};

/// Abbreviations whose first appearance must follow "（".
const glossed_abbreviations = [_][]const u8{ "CRF", "fps", "GPU" };

/// Headings in the order of `contracts/help-texts.md` 2, with the six
/// replacements of 1.
const expected_titles = [_][]const u8{
    // 2.1 Export modal (11).
    "出力タイプ＆形式",
    "動き",
    "大きさ",
    "PNG（静止画の形式）の圧縮",
    "JPG（静止画の形式）の画質",
    "SVG（図形で書く画像の形式）の書き方",
    "ループ回数",
    "コーデック",
    "動画の画質の値（CRF）",
    "速度プリセット",
    "オーバーレイ表示",
    // 2.2 Right panel (5).
    "表示モード",
    "点の大きさ",
    "線幅",
    "断面",
    "カラーマップ",
    // 2.3 Left panel (9). `013` (FR-004): the names of the parts as renamed.
    "カラー",
    "不透明度",
    "横（X 軸の方向）のずらし",
    "比較モード",
    "カラー範囲",
    "共通の変数を適用",
    "比較サマリ",
    "時間変数",
    "時間の候補を探す",
    // 2.4 Others (3).
    "テーマ",
    "このフォルダを開く",
    "再生の速さ（fps）",
    // `013`: the panel headings (2).
    "データ・レイヤー",
    "インスペクタ・解析",
};

fn isWordByte(b: u8) bool {
    return std.ascii.isAlphanumeric(b) or b == '_' or b == '.' or b == '%';
}

fn isNumberWord(word: []const u8) bool {
    for (word) |b| {
        if (!(std.ascii.isDigit(b) or b == '%' or b == '.')) return false;
    }
    return true;
}

fn isAllowedWord(word: []const u8) bool {
    if (std.mem.indexOfScalar(u8, word, '_') != null) return false;
    if (isNumberWord(word)) return true;
    for (allowed_words) |w| {
        if (std.mem.eql(u8, w, word)) return true;
    }
    return false;
}

/// Checks the word and gloss rules of `contracts/help-texts.md` 1 on `text`.
fn expectWordRules(text: []const u8) !void {
    return checkWordRules(text, false);
}

/// `expectWordRules`; `quiet` skips the message (for the checker's own
/// negative cases).
fn checkWordRules(text: []const u8, quiet: bool) !void {
    var i: usize = 0;
    var seen: [glossed_abbreviations.len]bool = @splat(false);
    while (i < text.len) {
        if (!isWordByte(text[i])) {
            i += 1;
            continue;
        }
        const start = i;
        while (i < text.len and isWordByte(text[i])) i += 1;
        const word = text[start..i];
        if (!isAllowedWord(word)) {
            if (!quiet) std.debug.print("word not allowed: \"{s}\" in \"{s}\"\n", .{ word, text });
            return error.TestUnexpectedResult;
        }
        for (glossed_abbreviations, 0..) |abbr, k| {
            if (seen[k] or !std.mem.eql(u8, abbr, word)) continue;
            seen[k] = true;
            if (!std.mem.endsWith(u8, text[0..start], "（")) {
                if (!quiet) std.debug.print("first \"{s}\" is not glossed in \"{s}\"\n", .{ abbr, text });
                return error.TestUnexpectedResult;
            }
        }
    }
}

test "T025 (green in T031) help topics match the 28 places of contracts/help-texts.md" {
    try std.testing.expectEqual(@as(usize, 28), all_topics.len - 2);
    try std.testing.expectEqual(expected_titles.len, all_topics.len);
    // 11 export modal + 5 right panel + 9 left panel + 3 others (+ 2 of 013).
    try std.testing.expectEqual(@as(usize, 11 + 5 + 9 + 3), expected_titles.len - 2);
    try std.testing.expectEqual(HelpTopic.export_overlays, all_topics[10]);
    try std.testing.expectEqual(HelpTopic.colormap, all_topics[15]);
    try std.testing.expectEqual(HelpTopic.find_time_candidates, all_topics[24]);
    for (all_topics, expected_titles) |topic, want| {
        try std.testing.expectEqualStrings(want, title(topic));
    }
}

test "T025 (green in T031) every help text is 1 to 120 characters and every heading is set" {
    for (all_topics) |topic| {
        try std.testing.expect(title(topic).len > 0);
        const text = body(topic);
        try std.testing.expect(text.len > 0);
        try std.testing.expect(std.unicode.utf8ValidateSlice(text));
        const chars = try std.unicode.utf8CountCodepoints(text);
        if (chars > max_body_chars) {
            std.debug.print("{s}: {d} characters\n", .{ @tagName(topic), chars });
            return error.TestUnexpectedResult;
        }
    }
}

test "T025 (green in T031) headings and texts use only allowed Latin words, glossed abbreviations and no internal names" {
    for (all_topics) |topic| {
        try expectWordRules(title(topic));
        try expectWordRules(body(topic));
    }
    // The checker itself rejects internal names and unglossed abbreviations.
    try std.testing.expectError(error.TestUnexpectedResult, checkWordRules("ui_scale を変えます。", true));
    try std.testing.expectError(error.TestUnexpectedResult, checkWordRules("Foo を選びます。", true));
    try std.testing.expectError(error.TestUnexpectedResult, checkWordRules("CRF の値です。", true));
    try expectWordRules("画質の値（CRF）です。CRF は 0 から 51 です。");
    try expectWordRules("H.264・3D・100%・アニメSVG");
}

test "T025 (green in T031) help places, headings and texts are not duplicated" {
    for (all_topics, 0..) |a, i| {
        for (all_topics[i + 1 ..]) |b| {
            try std.testing.expect(a != b);
            try std.testing.expect(!std.mem.eql(u8, title(a), title(b)));
            try std.testing.expect(!std.mem.eql(u8, body(a), body(b)));
        }
    }
}

// T021 (`012-bugfix-and-reload`): FR-009, `contracts/gui-behavior.md` 3.

test "T021 the comparison card is called 「比較サマリ」 in its help heading and text" {
    try std.testing.expectEqualStrings("比較サマリ", title(.comparison_table));
    try std.testing.expectEqualStrings("レイヤーごとの名前・ステップ・値の範囲を、3D 表示の右上の比較サマリに出します。", body(.comparison_table));
    for (all_topics) |topic| {
        try std.testing.expect(std.mem.indexOf(u8, title(topic), "比較表") == null);
        try std.testing.expect(std.mem.indexOf(u8, body(topic), "比較表") == null);
    }
}

// T006 (`013-panel-and-preferences`): FR-017, data-model 2.

test "013 T006 the two panel headings have their own help after the 28 of 011" {
    try std.testing.expectEqual(@as(usize, 30), all_topics.len);
    try std.testing.expectEqual(HelpTopic.left_panel, all_topics[28]);
    try std.testing.expectEqual(HelpTopic.right_panel, all_topics[29]);
    try std.testing.expectEqualStrings("データ・レイヤー", title(.left_panel));
    try std.testing.expectEqualStrings("インスペクタ・解析", title(.right_panel));
    // What the whole panel does, and that each part explains itself on hover.
    for ([_]HelpTopic{ .left_panel, .right_panel }) |topic| {
        try std.testing.expect(std.mem.indexOf(u8, body(topic), "マウスを重ねると説明が出ます") != null);
    }
}
