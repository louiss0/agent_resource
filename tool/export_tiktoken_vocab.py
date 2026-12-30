"""Export a tiktoken encoding vocabulary and adversarial golden corpus.

Usage:
  uv run --no-project --with tiktoken python tool/export_tiktoken_vocab.py
"""

from __future__ import annotations

import base64
import gzip
import hashlib
import json
from pathlib import Path

import tiktoken


def encode_vocab_payload(mergeable_ranks: dict[bytes, int]) -> tuple[bytes, int]:
    ranks = sorted(mergeable_ranks.items(), key=lambda kv: kv[1])
    if [rank for _, rank in ranks] != list(range(len(ranks))):
        raise ValueError("Expected contiguous ranks starting at 0")
    buf = bytearray()
    for token_bytes, _ in ranks:
        if len(token_bytes) >= 256:
            raise ValueError(f"Token byte length {len(token_bytes)} exceeds uint8")
        buf.append(len(token_bytes))
        buf.extend(token_bytes)
    compressed = gzip.compress(bytes(buf), compresslevel=9, mtime=0)
    return compressed, len(ranks)


def write_dart_vocab(
    out_path: Path,
    encoding_name: str,
    const_prefix: str,
    mergeable_ranks: dict[bytes, int],
    special_tokens: dict[str, int],
) -> None:
    compressed, count = encode_vocab_payload(mergeable_ranks)
    sha256 = hashlib.sha256(compressed).hexdigest()
    b64 = base64.b64encode(compressed).decode("ascii")
    chunk_size = 76
    lines = [
        "// GENERATED FILE — DO NOT EDIT.",
        f"// Source: tiktoken {tiktoken.__version__} ({encoding_name})",
        f"// Gzipped payload: {len(compressed)} bytes, SHA-256: {sha256}",
        "// Format: repeated [uint8 length][length raw token bytes] in rank order.",
        "",
        f"const int {const_prefix}VocabCount = {count};",
        f"const String {const_prefix}VocabGzipSha256 = '{sha256}';",
        f"const Map<String, int> {const_prefix}SpecialTokens = <String, int>{{",
    ]
    for token, token_id in sorted(special_tokens.items(), key=lambda kv: kv[1]):
        escaped = token.replace("\\", "\\\\").replace("'", "\\'")
        lines.append(f"  '{escaped}': {token_id},")
    lines.append("};")
    lines.append("")
    lines.append(f"const String {const_prefix}VocabGzipBase64 =")
    for i in range(0, len(b64), chunk_size):
        chunk = b64[i : i + chunk_size]
        suffix = ";" if i + chunk_size >= len(b64) else ""
        lines.append(f"    '{chunk}'{suffix}")
    lines.append("")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(lines), encoding="utf-8", newline="\n")


def build_golden_cases() -> list[tuple[str, str]]:
    return [
        ("empty", ""),
        ("single_ascii", "a"),
        ("single_space", " "),
        ("single_newline", "\n"),
        ("single_cr", "\r"),
        ("single_crlf", "\r\n"),
        ("hello_world", "Hello, world!"),
        ("contractions_lower", "don't can't won't it's we'll you've they're i'd i'm"),
        ("contractions_upper", "DON'T IT'S WE'LL YOU'VE THEY'RE I'D I'M"),
        ("contractions_mixed", "I'Ll you'Ve They'Re Isn'T 's 't 'd 'm 'll 've 're"),
        ("whitespace_runs", "  \n   \n    \n        \t\t  end"),
        ("whitespace_trailing", "alpha   \nbeta\t  \ngamma   "),
        ("whitespace_only", "   \n\n\t  \r\n   "),
        ("crlf_lines", "first line\r\nsecond line\r\n\r\nthird line\r\n"),
        ("mixed_line_endings", "lf\ncrlf\r\ncr\rend\n"),
        ("numbers", "0 1 12 123 1234 12345 1234567890 -3.14159 0xDEAD_BEEF"),
        ("punctuation", "... --- !!! ??? () [] {} <> :: ; ; += => -> // /* */"),
        ("markdown", "# Title\n\n- item 1\n- item 2\n\n```dart\nvoid main() {}\n```\n"),
        ("unicode_latin", "café naïve résumé über façade jalapeño Ångström"),
        ("unicode_greek_cyrillic", "Ελληνικά Привет мир ΑαΒβ Ωω"),
        ("unicode_bidi_indic", "مرحبا بالعالم שלום עולם नमस्ते दुनिया"),
        ("cjk_chinese", "你好，世界！这是一个分词测试。"),
        ("cjk_japanese", "こんにちは世界。カタカナと漢字のテストです。"),
        ("cjk_korean", "안녕하세요 세계! 토큰화 테스트입니다."),
        ("emoji_simple", "😀🎉🚀🔥✨❤️👍"),
        ("emoji_zwj_and_flags", "👨‍👩‍👧‍👦 🇺🇸 🇯🇵 👍🏽 1️⃣ 🏳️‍🌈"),
        ("special_literal_text", "prefix <|endoftext|> <|fim_prefix|> <|endofprompt|> suffix"),
        (
            "realistic_instruction_crlf",
            "Use exact tokenization.\r\n"
            "Do NOT normalize CRLF -> LF.\r\n"
            "Count UTF-8 bytes: café (5 bytes), 你好 (6 bytes), 🚀 (4 bytes).\r\n"
            "   Indented line with trailing spaces   \r\n",
        ),
    ]


def write_golden_fixture(out_path: Path, encoding_name: str, enc: tiktoken.Encoding) -> None:
    cases = []
    for name, text in build_golden_cases():
        ids = enc.encode(text, disallowed_special=())
        token_bytes = [enc.decode_single_token_bytes(token_id) for token_id in ids]
        offsets = []
        cursor = 0
        for b in token_bytes:
            offsets.append([cursor, cursor + len(b)])
            cursor += len(b)
        assert cursor == len(text.encode("utf-8")), f"Offset mismatch in {name}"
        cases.append(
            {
                "name": name,
                "text": text,
                "ids": ids,
                "offsets": offsets,
            }
        )
    payload = {
        "encoding": encoding_name,
        "tiktokenVersion": tiktoken.__version__,
        "cases": cases,
    }
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
        newline="\n",
    )


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    for encoding_name, const_prefix, file_prefix in [
        ("cl100k_base", "cl100kBase", "cl100k_base"),
        ("o200k_base", "o200kBase", "o200k_base"),
    ]:
        enc = tiktoken.get_encoding(encoding_name)
        write_dart_vocab(
            out_path=root / "lib" / "src" / "visualize" / f"{file_prefix}_vocab.dart",
            encoding_name=encoding_name,
            const_prefix=const_prefix,
            mergeable_ranks=enc._mergeable_ranks,
            special_tokens=enc._special_tokens,
        )
        write_golden_fixture(
            out_path=root / "test" / "fixtures" / "visualize" / f"{file_prefix}_golden.json",
            encoding_name=encoding_name,
            enc=enc,
        )
        print(f"Exported {encoding_name} vocab and golden fixture.")


if __name__ == "__main__":
    main()
