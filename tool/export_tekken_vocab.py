"""Export Mistral Tekken (Apache 2.0) vocabulary and golden corpus.

Usage:
  uv run --no-project --with mistral-common python tool/export_tekken_vocab.py
"""

from __future__ import annotations

import base64
import gzip
import hashlib
import json
import os
from pathlib import Path

import mistral_common
from mistral_common.tokens.tokenizers.tekken import Tekkenizer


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
        ("whitespace_runs", "  \n   \n    \n        \t\t  end"),
        ("crlf_lines", "first line\r\nsecond line\r\n\r\nthird line\r\n"),
        ("numbers", "0 1 12 123 12345 1234567890 -3.14159"),
        ("punctuation", "... --- !!! ??? () [] {} <> :: ; ; += => -> // /* */"),
        ("markdown", "# Title\n\n- item 1\n- item 2\n\n```dart\nvoid main() {}\n```\n"),
        ("unicode_latin", "café naïve résumé über façade jalapeño Ångström"),
        ("unicode_greek_cyrillic", "Ελληνικά Привет мир ΑαΒβ Ωω"),
        ("cjk_chinese", "你好，世界！这是一个分词测试。"),
        ("cjk_japanese", "こんにちは世界。カタカナと漢字のテストです。"),
        ("cjk_korean", "안녕하세요 세계! 토큰화 테스트입니다."),
        ("emoji_simple", "😀🎉🚀🔥✨❤️👍"),
        ("emoji_zwj_and_flags", "👨‍👩‍👧‍👦 🇺🇸 🇯🇵 👍🏽"),
        (
            "realistic_instruction_crlf",
            "Use exact tokenization.\r\n"
            "Do NOT normalize CRLF -> LF.\r\n"
            "Count UTF-8 bytes: café (5 bytes), 你好 (6 bytes), 🚀 (4 bytes).\r\n",
        ),
    ]


def main() -> None:
    root = Path(__file__).resolve().parent.parent
    tekken_path = (
        Path(os.path.dirname(mistral_common.__file__))
        / "data"
        / "tekken_240911.json"
    )
    tok = Tekkenizer.from_file(str(tekken_path))
    ranks = sorted(tok._model._mergeable_ranks.items(), key=lambda kv: kv[1])
    assert [r for _, r in ranks] == list(range(len(ranks)))

    buf = bytearray()
    for token_bytes, _ in ranks:
        assert len(token_bytes) < 256
        buf.append(len(token_bytes))
        buf.extend(token_bytes)
    compressed = gzip.compress(bytes(buf), compresslevel=9, mtime=0)
    sha256 = hashlib.sha256(compressed).hexdigest()
    b64 = base64.b64encode(compressed).decode("ascii")

    chunk_size = 76
    lines = [
        "// GENERATED FILE — DO NOT EDIT.",
        f"// Source: mistral-common {mistral_common.__version__} (tekken_240911.json, Apache 2.0)",
        f"// Gzipped payload: {len(compressed)} bytes, SHA-256: {sha256}",
        "// Format: repeated [uint8 length][length raw token bytes] in rank order.",
        "",
        f"const int mistralTekkenVocabCount = {len(ranks)};",
        f"const String mistralTekkenVocabGzipSha256 = '{sha256}';",
        "const String mistralTekkenVocabGzipBase64 =",
    ]
    for i in range(0, len(b64), chunk_size):
        chunk = b64[i : i + chunk_size]
        suffix = ";" if i + chunk_size >= len(b64) else ""
        lines.append(f"    '{chunk}'{suffix}")
    lines.append("")

    vocab_out = root / "lib" / "src" / "visualize" / "mistral_tekken_vocab.dart"
    vocab_out.write_text("\n".join(lines), encoding="utf-8", newline="\n")

    cases = []
    for name, text in build_golden_cases():
        ids = tok.encode(text, bos=False, eos=False)
        offsets = []
        cursor = 0
        for tid in ids:
            piece_bytes = tok._model.decode_single_token_bytes(tid - tok.num_special_tokens)
            offsets.append([cursor, cursor + len(piece_bytes)])
            cursor += len(piece_bytes)
        assert cursor == len(text.encode("utf-8")), f"Offset mismatch in {name}"
        cases.append({"name": name, "text": text, "ids": ids, "offsets": offsets})

    fixture_out = root / "test" / "fixtures" / "visualize" / "mistral_tekken_golden.json"
    fixture_out.write_text(
        json.dumps(
            {
                "encoding": "mistral:tekken",
                "mistralCommonVersion": mistral_common.__version__,
                "cases": cases,
            },
            ensure_ascii=False,
            indent=2,
        )
        + "\n",
        encoding="utf-8",
        newline="\n",
    )
    print(f"Exported mistral:tekken vocab ({len(compressed)} bytes gzipped) and golden fixture.")


if __name__ == "__main__":
    main()
