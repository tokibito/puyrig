# 残りの項目を作り、最初の例を通す

- 種類: 機能
- 優先度: 高

設計の 5 章のうち、まだないもの。

- [ ] `apt`（`debconf` を含む）、`deb`、`apt_repository`、`ppa`
- [ ] `download`（照合、展開）と、対象に残す記録
- [ ] `service`（登録、`restart_on`、`reload_on`）。systemd の動くコンテナか VM で確かめる
- [ ] `user`、`group`、`timezone`、`locale`
- [ ] 長くかかる項目の途中の表示
- [ ] [開発環境の例](../dev-environment.md)を `examples/dev/` に作り、Ubuntu 24.04 の VM で 2 回実行する（最初の合格条件）
