// tools/lib/lua-scan.js
// Shared Lua lexical helpers for the refactor tooling.
//
// Two consumers:
//   * tools/code-metrics.js        -- needs per-line "is this a comment?" classification
//   * tools/comment-strip-check.js -- needs a comment-free, whitespace-normalized token
//                                     stream so "only comments changed" can be proven.
//
// Scope: real lexical scanning, not regex. Comments and strings are told apart:
//   --[[ ... ]] / --[==[ ... ]==]   long comments   (removed)
//   [[ ... ]] / [==[ ... ]==]       long strings    (kept verbatim)
//   "..." / '...' with backslash escapes            (kept verbatim)
// A `--` inside a string is string content, not a comment, and vice versa.

function longBracketLevel(src, pos) {
  if (src[pos] !== '[') return -1;
  let j = pos + 1;
  let level = 0;
  while (src[j] === '=') { level++; j++; }
  if (src[j] !== '[') return -1;
  return level;
}

function closeOf(level) {
  return ']' + '='.repeat(level) + ']';
}

// Scan from `from` to the end of a quoted string. Returns the index just past the
// closing quote (or src.length when unterminated).
function skipQuoted(src, from) {
  const quote = src[from];
  let i = from + 1;
  while (i < src.length) {
    const c = src[i];
    if (c === '\\') { i += 2; continue; }
    if (c === quote) return i + 1;
    if (c === '\n') return i; // unterminated: let the caller keep going
    i++;
  }
  return i;
}

// Scan to the end of a long bracket opened at `from`. Returns index just past the close.
function skipLongBracket(src, from, level) {
  const close = closeOf(level);
  const start = from + level + 2;
  const idx = src.indexOf(close, start);
  return idx < 0 ? src.length : idx + close.length;
}

// Per-line comment/code classification.
// Returns [{ code: bool, comment: bool }] aligned with src.split(/\r?\n/).
// A line holding both `local x = 1 -- note` is code (and also comment) — metrics count
// it as code, which is why the two flags are separate.
function classifyLines(src) {
  const lines = [{ code: false, comment: false }];
  const cur = () => lines[lines.length - 1];
  let i = 0;

  const bumpNewlines = (from, to) => {
    for (let k = from; k < to; k++) {
      if (src[k] === '\n') lines.push({ code: false, comment: false });
    }
  };

  while (i < src.length) {
    const c = src[i];

    if (c === '\n') { lines.push({ code: false, comment: false }); i++; continue; }
    if (c === ' ' || c === '\t' || c === '\r' || c === '\f' || c === '\v') { i++; continue; }

    if (c === '-' && src[i + 1] === '-') {
      cur().comment = true;
      const level = longBracketLevel(src, i + 2);
      if (level >= 0) {
        const startLine = lines.length;
        const end = skipLongBracket(src, i + 2, level);
        bumpNewlines(i, end);
        for (let k = startLine; k < lines.length; k++) lines[k].comment = true;
        i = end;
      } else {
        while (i < src.length && src[i] !== '\n') i++;
      }
      continue;
    }

    if (c === '[') {
      const level = longBracketLevel(src, i);
      if (level >= 0) {
        const startLine = lines.length;
        cur().code = true;
        const end = skipLongBracket(src, i, level);
        bumpNewlines(i, end);
        for (let k = startLine; k < lines.length; k++) lines[k].code = true;
        i = end;
        continue;
      }
    }

    if (c === '"' || c === "'") {
      cur().code = true;
      const end = skipQuoted(src, i);
      bumpNewlines(i, end);
      i = end;
      continue;
    }

    cur().code = true;
    i++;
  }

  return lines;
}

// Comment-free, whitespace-collapsed token stream.
// Whitespace runs become one space; comments become a space boundary; string literals
// are copied verbatim so their internal whitespace still counts as content.
function normalizeCode(src) {
  let out = '';
  let pendingSpace = false;
  let i = 0;

  const flush = (raw) => {
    if (pendingSpace && out && !out.endsWith(' ')) out += ' ';
    pendingSpace = false;
    out += raw;
  };

  while (i < src.length) {
    const c = src[i];

    if (c === ' ' || c === '\t' || c === '\r' || c === '\n' || c === '\f' || c === '\v') {
      pendingSpace = true;
      i++;
      continue;
    }

    if (c === '-' && src[i + 1] === '-') {
      pendingSpace = true;
      const level = longBracketLevel(src, i + 2);
      i = level >= 0 ? skipLongBracket(src, i + 2, level) : (() => {
        while (i < src.length && src[i] !== '\n') i++;
        return i;
      })();
      continue;
    }

    if (c === '[') {
      const level = longBracketLevel(src, i);
      if (level >= 0) {
        const end = skipLongBracket(src, i, level);
        flush(src.slice(i, end));
        i = end;
        continue;
      }
    }

    if (c === '"' || c === "'") {
      const end = skipQuoted(src, i);
      flush(src.slice(i, end));
      i = end;
      continue;
    }

    flush(c);
    i++;
  }

  return out.trim();
}

module.exports = { classifyLines, normalizeCode };
