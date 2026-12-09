#!/usr/bin/env python3
"""
Build compact mmap-ready FR & EN frequency dictionaries (`fr.tfd`, `en.tfd`)
and auto-computed bilingual collision tables for TalkFlow.

Sources & Licenses:
- wordfreq (https://pypi.org/project/wordfreq/):
  Code: Apache-2.0
  Data: CC-BY-SA 4.0 (Robyn Speer, 2022, "wordfreq: v3.0")

Usage:
    uv run --python 3.12 --with wordfreq python3 scripts/build-dictionaries.py

Binary Format (TFD1, little-endian):
    Header (40 bytes):
        0..4   magic ("TFD1")
        4..8   version (uint32 = 1)
        8..12  wordCount (uint32, <= 65535)
        12..16 wordIndexOffset (uint32)   -> wordCount * uint32 offsets into wordBlob
        16..20 wordBlobOffset (uint32)    -> packed entries: [foldedLen: u8][wordLen: u8][zipfByte: u8][folded ASCII][UTF-8 word]
        20..24 deleteCount (uint32)       -> unique SymSpell delete hashes
        24..28 deleteIndexOffset (uint32) -> deleteCount * (hash32: u32, meta: u32 = (postingStart << 8) | postingCount)
        28..32 postingOffset (uint32)     -> posting indices (uint16 word index, sorted by Zipf desc)
        32..36 reserved0 (uint32 = 0)
        36..40 reserved1 (uint32 = 0)
"""

from __future__ import annotations

import os
import re
import struct
import unicodedata
from collections import defaultdict
from pathlib import Path

import wordfreq

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "Packages" / "TalkFlowCore" / "Sources" / "TalkFlowCore" / "Resources" / "Dictionaries"
GENERATED_SWIFT = ROOT / "Packages" / "TalkFlowCore" / "Sources" / "TalkFlowCore" / "Models" / "GeneratedFastCorrections.swift"

MAX_WORDS_PER_LANG = 55_000
DELETE2_TOP_N = 4_000
DELETE1_PREFIX_LEN = 10
DELETE2_PREFIX_LEN = 6
MAX_POSTINGS_PER_DELETE = 5

FR_PATTERN = re.compile(r"^[a-zàâäæçéèêëîïôöœùûüÿ]+(['-][a-zàâäæçéèêëîïôöœùûüÿ]+)*$")
EN_PATTERN = re.compile(r"^[a-z]+(['-][a-z]+)*$")

# Real unaccented French words that legitimately coexist with a more frequent accented homograph.
FR_VALID_UNACCENTED_HOMOGRAPHS = {
    "a", "ou", "la", "du", "sur", "mur", "des", "de", "mais",
    "cote", "tache", "jeune", "pres", "prive", "cru", "mat", "age",
    "bois", "sale", "mode", "pate", "pale", "file", "pile", "rive",
    "pose", "rose", "tome", "notre", "votre", "ce", "ne", "se", "le",
    "me", "te", "je", "que", "un", "en", "on", "et", "est", "son",
    "ses", "ces", "mes", "tes", "nos", "vos", "leur", "leurs",
    "peche", "foret", "crois", "dit", "fit", "fut", "eut", "sut",
    "put", "vut", "dut", "crut", "parut", "mure", "sure", "surs",
    "cotes", "taches", "jeunes", "sales", "pates", "pales",
}

# Common French contractions & hyphenated words that wordfreq tokenizes across apostrophe/hyphen.
FR_SUPPLEMENTAL_WORDS = [
    ("c'est", 6.70), ("n'est", 6.54), ("j'ai", 6.24), ("qu'il", 6.56),
    ("qu'ils", 5.60), ("qu'on", 5.85), ("qu'elle", 5.75), ("qu'elles", 5.10),
    ("qu'est", 5.70), ("d'accord", 5.40), ("d'ailleurs", 5.25), ("d'habitude", 4.95),
    ("d'où", 5.15), ("j'avais", 5.20), ("j'en", 5.45), ("j'y", 5.10),
    ("j'aime", 5.30), ("j'espère", 4.90), ("j'étais", 5.15), ("j'aurai", 4.65),
    ("j'aurais", 4.85), ("s'est", 5.90), ("s'il", 5.75), ("c'était", 5.70),
    ("l'appli", 4.20), ("l'application", 4.70), ("l'écran", 4.85), ("l'option", 4.50),
    ("l'heure", 5.30), ("l'autre", 5.40), ("l'homme", 5.35), ("l'eau", 5.25),
    ("peut-être", 5.97), ("là-bas", 5.29), ("c'est-à-dire", 5.05),
    ("rendez-vous", 5.20), ("aujourd'hui", 5.62), ("jusqu'à", 5.48), ("quelqu'un", 5.45),
    ("après-midi", 5.05), ("week-end", 5.10), ("est-ce", 5.65), ("parce", 5.80),
]

# Canonical fast corrections (FR and EN). Collisions with the opposite language are computed automatically.
CANONICAL_FR_FAST_CORRECTIONS: dict[str, str] = {
    "ca": "ça",
    "cest": "c'est",
    "cetait": "c'était",
    "jai": "j'ai",
    "javais": "j'avais",
    "jen": "j'en",
    "jy": "j'y",
    "jaime": "j'aime",
    "jsuis": "je suis",
    "quil": "qu'il",
    "quils": "qu'ils",
    "quon": "qu'on",
    "quest": "qu'est",
    "daccord": "d'accord",
    "aujourdhui": "aujourd'hui",
    "quelquun": "quelqu'un",
    "peutetre": "peut-être",
    "aussitot": "aussitôt",
    "bientot": "bientôt",
    "plutot": "plutôt",
    "tres": "très",
    "deja": "déjà",
    "voila": "voilà",
    "apres": "après",
    "etre": "être",
    "ete": "été",
    "meme": "même",
    "memes": "mêmes",
    "probleme": "problème",
    "problemes": "problèmes",
    "systeme": "système",
    "reponse": "réponse",
    "repondre": "répondre",
    "telephone": "téléphone",
    "numero": "numéro",
    "desole": "désolé",
    "desolee": "désolée",
    "genial": "génial",
    "idee": "idée",
    "idees": "idées",
    "verifie": "vérifie",
    "verifier": "vérifier",
    "reglages": "réglages",
    "reglage": "réglage",
    "dictee": "dictée",
    "arrete": "arrête",
    "arreter": "arrêter",
    "fenetre": "fenêtre",
    "fete": "fête",
    "tete": "tête",
    "pret": "prêt",
    "prete": "prête",
    "jusqua": "jusqu'à",
    "dou": "d'où",
    "d'ou": "d'où",
    "lappli": "l'appli",
    "lapplication": "l'application",
    "lecran": "l'écran",
    "loption": "l'option",
    "dailleurs": "d'ailleurs",
    "dabitude": "d'habitude",
    "dhabitude": "d'habitude",
    "nest": "n'est",
    "sest": "s'est",
    "cava": "ça va",
}

# English contractions that are NOT valid uncontracted English words
CANONICAL_EN_FAST_CORRECTIONS: dict[str, str] = {
    "im": "I'm",
    "ive": "I've",
    "dont": "don't",
    "cant": "can't",
    "didnt": "didn't",
    "doesnt": "doesn't",
    "isnt": "isn't",
    "wasnt": "wasn't",
    "werent": "weren't",
    "arent": "aren't",
    "havent": "haven't",
    "hasnt": "hasn't",
    "hadnt": "hadn't",
    "wouldnt": "wouldn't",
    "couldnt": "couldn't",
    "shouldnt": "shouldn't",
    "youre": "you're",
    "theyre": "they're",
    "thats": "that's",
    "whats": "what's",
    "whos": "who's",
    "wheres": "where's",
    "theres": "there's",
    "heres": "here's",
    "shes": "she's",
    "weve": "we've",
    "theyve": "they've",
    "youve": "you've",
    "youll": "you'll",
    "theyll": "they'll",
    "youd": "you'd",
    "theyd": "they'd",
    "wont": "won't",
    "were": "we're",
    "well": "we'll",
    "its": "it's",
    "id": "I'd",
    "ill": "I'll",
    "hes": "he's",
    "lets": "let's",
}

# Always treated as ambiguous/colliding in EN because they are valid English words themselves
EN_SELF_COLLIDING_WORDS = {"wont", "were", "well", "its", "id", "ill", "lets", "hes"}

# French-only abbreviations/unaccented forms that appear in noisy web EN corpora (e.g. names/Spanish)
# but are NOT standard English dictionary words.
FR_NON_ENGLISH_CONTRACTIONS = {"jai", "jaime", "deja", "tres", "dou", "numero", "tete"}

# Valid English words / loanwords / names that collide with French fast corrections
EXPLICIT_EN_COLLISIONS = {"quest", "nest", "telephone", "genial", "meme", "memes", "fete", "voila", "jen", "cava", "ca"}


def fold_ascii(word: str) -> str:
    nfkd = unicodedata.normalize("NFKD", word.lower())
    out = []
    for ch in nfkd:
        if unicodedata.combining(ch):
            continue
        if ch == "œ":
            out.append("oe")
        elif ch == "æ":
            out.append("ae")
        elif ch == "’":
            out.append("'")
        else:
            out.append(ch)
    return "".join(out)


def fnv1a_32(data: bytes) -> int:
    h = 0x811C9DC5
    for b in data:
        h ^= b
        h = (h * 0x01000193) & 0xFFFFFFFF
    return h


def quantize_zipf(zipf: float) -> int:
    return max(1, min(255, int(round(zipf * 32.0))))


def build_language_wordlist(lang: str) -> list[tuple[str, float]]:
    pat = FR_PATTERN if lang == "fr" else EN_PATTERN
    raw = wordfreq.get_frequency_dict(lang)
    candidates: dict[str, float] = {}

    for word in raw:
        if not (1 <= len(word) <= 28):
            continue
        if not pat.match(word):
            continue
        z = wordfreq.zipf_frequency(word, lang)
        if z <= 0.0:
            continue
        candidates[word] = z

    if lang == "fr":
        for word, z in FR_SUPPLEMENTAL_WORDS:
            if word not in candidates or candidates[word] < z:
                candidates[word] = z

        # Remove unaccented web-French typos when an accented sibling is >= 1.0 Zipf higher
        by_fold: dict[str, list[tuple[str, float]]] = defaultdict(list)
        for w, z in candidates.items():
            by_fold[fold_ascii(w)].append((w, z))

        to_remove = set()
        for folded, group in by_fold.items():
            if len(group) < 2 or len(folded) < 3:
                continue
            if folded in FR_VALID_UNACCENTED_HOMOGRAPHS:
                continue
            group.sort(key=lambda x: -x[1])
            best_w, best_z = group[0]
            if best_w != folded and folded in candidates:
                if best_z - candidates[folded] >= 1.0:
                    to_remove.add(folded)
        for w in to_remove:
            del candidates[w]

    items = sorted(candidates.items(), key=lambda x: (-x[1], x[0]))
    return items[:MAX_WORDS_PER_LANG]


def generate_deletes(folded: str, max_dist: int, max_prefix: int) -> set[str]:
    prefix = folded[:max_prefix]
    results: set[str] = set()
    if max_dist >= 1 and len(prefix) >= 2:
        for i in range(len(prefix)):
            d1 = prefix[:i] + prefix[i + 1 :]
            if d1:
                results.add(d1)
                if max_dist >= 2 and len(d1) >= 2:
                    for j in range(i, len(d1)):
                        d2 = d1[:j] + d1[j + 1 :]
                        if d2:
                            results.add(d2)
    return results


def write_tfd(lang: str, words_by_freq: list[tuple[str, float]], out_path: Path) -> None:
    # Sort entries by (folded_ascii_bytes, utf8_bytes) for zero-allocation binary search & prefix scan
    enriched = []
    for rank, (word, zipf) in enumerate(words_by_freq):
        folded = fold_ascii(word).encode("ascii", errors="ignore")
        utf8 = word.encode("utf-8")
        if not folded or len(folded) > 255 or len(utf8) > 255:
            continue
        enriched.append((folded, utf8, quantize_zipf(zipf), rank))

    enriched.sort(key=lambda x: (x[0], x[1]))
    assert len(enriched) <= 65535, f"Too many words for UInt16 postings: {len(enriched)}"

    word_count = len(enriched)

    # Pack word blob & offsets
    word_offsets: list[int] = []
    word_blob = bytearray()
    for folded, utf8, z_byte, _ in enriched:
        word_offsets.append(len(word_blob))
        word_blob.append(len(folded))
        word_blob.append(len(utf8))
        word_blob.append(z_byte)
        word_blob.extend(folded)
        word_blob.extend(utf8)

    # Build SymSpell delete index (keyed by FNV1a-32 of ASCII-folded delete string)
    # Also index the folded string itself if it contains apostrophe/hyphen stripped (e.g. "cest" -> "c'est")
    delete_buckets: dict[int, list[tuple[int, int]]] = defaultdict(list)  # hash32 -> [(zipfByte, wordIdx)]

    for word_idx, (folded_bytes, _, z_byte, freq_rank) in enumerate(enriched):
        folded_str = folded_bytes.decode("ascii")
        # Include stripped punctuation form (e.g. "c'est" -> "cest", "peut-etre" -> "peutetre")
        stripped = folded_str.replace("'", "").replace("-", "")
        if stripped != folded_str and len(stripped) >= 2:
            h = fnv1a_32(stripped.encode("ascii"))
            delete_buckets[h].append((z_byte, word_idx))

        # Delete-1 for all words
        d1_set = generate_deletes(folded_str, max_dist=1, max_prefix=DELETE1_PREFIX_LEN)
        for d in d1_set:
            h = fnv1a_32(d.encode("ascii"))
            delete_buckets[h].append((z_byte, word_idx))

        # Delete-2 for top frequent words
        if freq_rank < DELETE2_TOP_N and len(folded_str) >= 4:
            d2_set = generate_deletes(folded_str, max_dist=2, max_prefix=DELETE2_PREFIX_LEN) - d1_set
            for d in d2_set:
                h = fnv1a_32(d.encode("ascii"))
                delete_buckets[h].append((z_byte, word_idx))

    # Deduplicate and cap each posting bucket by highest Zipf
    sorted_hashes = sorted(delete_buckets.keys())
    delete_index = bytearray()
    postings = bytearray()
    posting_cursor = 0

    for h in sorted_hashes:
        raw_items = delete_buckets[h]
        # Deduplicate word_idx keeping highest zipf
        best_by_idx: dict[int, int] = {}
        for zb, widx in raw_items:
            if widx not in best_by_idx or zb > best_by_idx[widx]:
                best_by_idx[widx] = zb
        ranked = sorted(best_by_idx.items(), key=lambda x: (-x[1], x[0]))[:MAX_POSTINGS_PER_DELETE]
        count = len(ranked)
        assert posting_cursor < (1 << 24), "Posting offset overflowed 24-bit limit"
        meta = (posting_cursor << 8) | count
        delete_index.extend(struct.pack("<II", h, meta))
        for widx, _ in ranked:
            postings.extend(struct.pack("<H", widx))
        posting_cursor += count

    delete_count = len(sorted_hashes)

    # Assemble binary file with 4-byte alignment
    header_size = 40
    word_index_offset = header_size
    word_index_bytes = struct.pack(f"<{word_count}I", *word_offsets)

    word_blob_offset = word_index_offset + len(word_index_bytes)
    # Pad word_blob to 4-byte boundary
    blob_pad = (-len(word_blob)) % 4
    word_blob.extend(b"\x00" * blob_pad)

    delete_index_offset = word_blob_offset + len(word_blob)
    posting_offset = delete_index_offset + len(delete_index)

    header = struct.pack(
        "<4sIIIIIIII",
        b"TFD1",
        1,
        word_count,
        word_index_offset,
        word_blob_offset,
        delete_count,
        delete_index_offset,
        posting_offset,
        0,
    ) + struct.pack("<I", 0)
    assert len(header) == header_size

    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(header)
        f.write(word_index_bytes)
        f.write(word_blob)
        f.write(delete_index)
        f.write(postings)

    size_kb = out_path.stat().st_size / 1024.0
    print(
        f"[{lang}] Wrote {out_path.name}: {word_count:,} words, {delete_count:,} delete buckets, "
        f"{posting_cursor:,} postings -> {size_kb:,.1f} KB ({size_kb/1024:.2f} MB)"
    )


def generate_collision_tables(fr_dict: dict[str, float], en_dict: dict[str, float]) -> None:
    """Auto-split FR and EN fast corrections into safe vs colliding using the opposite dictionary."""
    std_en_words: set[str] = set()
    dict_path = Path("/usr/share/dict/words")
    if dict_path.exists():
        std_en_words = {line.strip().lower() for line in dict_path.read_text(encoding="utf-8", errors="ignore").splitlines() if line.strip()}

    fr_safe: dict[str, str] = {}
    fr_colliding: dict[str, str] = {}
    for k, v in sorted(CANONICAL_FR_FAST_CORRECTIONS.items()):
        en_zipf = en_dict.get(k, 0.0)
        is_en_collision = (
            k in EXPLICIT_EN_COLLISIONS
            or (k not in FR_NON_ENGLISH_CONTRACTIONS and ((k in std_en_words and en_zipf >= 2.5) or en_zipf >= 3.55))
        )
        if is_en_collision:
            fr_colliding[k] = v
        else:
            fr_safe[k] = v

    en_safe: dict[str, str] = {}
    en_colliding_fr: dict[str, str] = {}
    en_self_colliding: dict[str, str] = {}
    for k, v in sorted(CANONICAL_EN_FAST_CORRECTIONS.items()):
        if k in EN_SELF_COLLIDING_WORDS:
            en_self_colliding[k] = v
        elif fr_dict.get(k, 0.0) >= 4.5:
            # High-frequency genuine French word (e.g. "dont" = 5.86 in FR)
            en_colliding_fr[k] = v
        else:
            en_safe[k] = v

    print(f"[collisions] FR safe: {len(fr_safe)}, FR colliding: {len(fr_colliding)} -> {sorted(fr_colliding.keys())}")
    print(f"[collisions] EN safe: {len(en_safe)}, EN colliding w/ FR: {sorted(en_colliding_fr.keys())}, EN self-colliding: {sorted(en_self_colliding.keys())}")

    def format_dict(d: dict[str, str]) -> str:
        lines = []
        for k, v in sorted(d.items()):
            escaped_k = k.replace("\\", "\\\\").replace('"', '\\"')
            escaped_v = v.replace("\\", "\\\\").replace('"', '\\"')
            lines.append(f'        "{escaped_k}": "{escaped_v}",')
        return "\n".join(lines)

    swift_code = f"""// Auto-generated by scripts/build-dictionaries.py — DO NOT EDIT MANUALLY.
// Collision sets are computed automatically against the opposite language's wordfreq dictionary.

import Foundation

public enum BilingualFastCorrections {{
    /// French fast corrections that do NOT collide with English dictionary words.
    /// Safe to auto-apply whenever P(fr) >= 0.30 (AZERTY or QWERTY).
    public static let frenchSafe: [String: String] = [
{format_dict(fr_safe)}
    ]

    /// French fast corrections whose ASCII form is a valid English word (e.g. quest, nest, meme, fete).
    /// Auto-applied ONLY when P(fr) >= 0.70; otherwise offered as a non-highlighted suggestion.
    public static let frenchColliding: [String: String] = [
{format_dict(fr_colliding)}
    ]

    /// English contractions that do NOT collide with valid uncontracted English or French words.
    /// Safe to auto-apply whenever P(en) >= 0.30 (AZERTY or QWERTY).
    public static let englishSafe: [String: String] = [
{format_dict(en_safe)}
    ]

    /// English contractions whose ASCII form is a genuine French word (e.g. "dont").
    /// Auto-applied ONLY when P(en) >= 0.65; otherwise offered as a suggestion when P(en) >= 0.25.
    public static let englishCollidingFrench: [String: String] = [
{format_dict(en_colliding_fr)}
    ]

    /// English contractions whose uncontracted form is itself a valid English word
    /// (e.g. wont, were, well, its, id, ill). Offered as suggestion only, or auto-applied on high-confidence EN bigrams.
    public static let englishSelfColliding: [String: String] = [
{format_dict(en_self_colliding)}
    ]
}}
"""
    GENERATED_SWIFT.write_text(swift_code, encoding="utf-8")
    print(f"[swift] Wrote {GENERATED_SWIFT.relative_to(ROOT)}")


def write_attribution() -> None:
    text = """TalkFlow Bilingual Frequency Dictionaries Attribution
=====================================================

The binary dictionary files (`fr.tfd`, `en.tfd`) are generated from the
`wordfreq` dataset via `scripts/build-dictionaries.py`.

Source: Robyn Speer (2022). wordfreq: v3.0.
URL: https://github.com/rspeer/wordfreq / https://pypi.org/project/wordfreq/
Code License: Apache-2.0
Data License: Creative Commons Attribution-ShareAlike 4.0 International (CC-BY-SA 4.0)
"""
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    (OUT_DIR / "ATTRIBUTION.txt").write_text(text, encoding="utf-8")


def main() -> None:
    fr_words = build_language_wordlist("fr")
    en_words = build_language_wordlist("en")

    write_tfd("fr", fr_words, OUT_DIR / "fr.tfd")
    write_tfd("en", en_words, OUT_DIR / "en.tfd")
    write_attribution()

    generate_collision_tables(dict(fr_words), dict(en_words))


if __name__ == "__main__":
    main()
