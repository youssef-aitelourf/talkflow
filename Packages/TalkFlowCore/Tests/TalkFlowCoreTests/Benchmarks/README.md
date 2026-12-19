# Autocorrect benchmark fixtures

- `autocorrect-corpus.tsv` — 1,792 French sentences extracted from the **Universal Dependencies French GSD** treebank (dev + test, UD_French-GSD), with gold accented homograph / accented-word targets (a/à, ou/où, la/là, du/dû, sur/sûr, ca/ça, des/dès, mur/mûr, jusqu'à, mots accentués). Target accents are stripped in the typed forms to simulate fast typing without accents.
  - Source: https://github.com/UniversalDependencies/UD_French-GSD (dev and test `.conllu`, converted to TSV; MWT surface forms preserved).
  - License: **CC BY-SA 4.0** — attribution to the UD French GSD treebank contributors. This fixture is a derived subset distributed under the same license.
- `autocorrect-edge-cases.tsv` — 164 hand-written everyday French/English (franglais) messages with an ideal expected final text.

These files are test-only; the benchmark test is disabled unless `TALKFLOW_RUN_BENCHMARKS=1`.
