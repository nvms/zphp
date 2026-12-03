// php's ext/pdo_sqlite/sqlite_sql_parser.re: the scanner pdo_parse_params
// uses for sqlite, which knows sqlite's backtick and bracket quoting. its
// quote rules take any byte inside, so re2c's longest match runs to the
// last closing character of the query
const pdo_driver = @import("../driver.zig");
const parser = @import("../sql_parser.zig");

const Scanner = pdo_driver.Scanner;
const Token = pdo_driver.Token;

pub fn scanner(s: *Scanner) Token {
    s.tok = s.cur;
    if (s.cur >= s.text.len) return .eoi;
    const ch = s.text[s.cur];
    const close: ?u8 = switch (ch) {
        '"', '\'', '`' => ch,
        '[' => ']',
        else => null,
    };
    if (close) |cl| if (parser.quotedRun(s, ch, cl, false)) |n| {
        s.cur = s.tok + n;
        return .text;
    };
    return parser.commonRules(s, ":?\"'`/[-");
}
