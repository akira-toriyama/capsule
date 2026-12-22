# capsule の運用方針

- **この repo を操作し、読むのは Claude Code だけ**（人間は編集せず、細かく読むこともない）。pull request の作成、push、
  merge、deploy、bake は、すべて自律して実行してよい。確認を待つために止まらず、品質を保証できるところまで進み続ける。
- **どの文書もコメントも、Claude Code に向けて書く。** 人間向けの配慮（翻訳した README、飾りのコメント、commit 本文の
  日本語の節）はしない。README.ja.md は置かない（2026-08-02 に削除した）。
- **VM と image は使い捨て**: VM を壊しても消してもホストへの影響は実質的に無いので、自由にしてよい。**破壊的変更をして
  よい**。きれいに壊し、互換層を残さない。
- **許可済み（ユーザー自身の言葉、2026-08-02）**: 検証のために、Swift アプリの各 repo を VM の中に clone してよい。
  `ghcr.io/akira-toriyama/demo-base` への push もしてよい。VM の作業は、確認を待たずに進める。
  ただし、push の許可は**使っていない**。層の再利用が無い（cirruslabs/tart#771）ため、registry への push は設計に
  含まれない。配布するのは、`make export` が作る `.tvm`（記録は [docs/design.md](docs/design.md) の §Image vs recipe と、
  Makefile に `push` target が無いこと）。許可は、registry が必要になる日のために残しておく。
- 目的: akira-toriyama の Swift アプリの family（wand、sill、prism、facet、…）のための、headless な GUI 検証環境
  （Tart VM）。設計の決定と測定した事実は、正本の [docs/design.md](docs/design.md) にある。
- Swift アプリの repo からこの環境に入る入り口は、dotfiles が管理する `macos-gui-verify` skill（capsule への経路は
  そこにある）。
