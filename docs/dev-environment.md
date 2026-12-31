# 最初の例: 開発環境

普段使っている Vagrantfile（Ubuntu 22.04）に相当する環境を、Ubuntu 24.04 に作る設定。puyrig の**最初の合格条件**で、2 回目の実行が
「変更なし」になれば合格とする。実装ができたら `examples/dev/` に置き、e2e でも使う。

これは使い方の 1 つで、puyrig の機能ではない。**ここに出てくるものは、[design.md](design.md) の汎用の項目だけで書く。**書けないものが
見つかったら、この例のための項目を足すのではなく、汎用の項目に何が足りないかを考える。

［確認］は 2026-12-31 に調べたか、使い捨てのコンテナで試したこと。設定全体はまだ動かしていない。

## 対応

| Vagrantfile の内容 | 使う項目 | 24.04 での注意 |
| --- | --- | --- |
| 開発用のパッケージ | `apt` | すべて 24.04 にある。`libz-dev` は仮想パッケージ［確認］ |
| 日本語のロケール、タイムゾーン | `apt`、`locale`、`timezone` | |
| Python 3.8〜3.12 | uv（`download` と `shell`）か、`ppa` と `apt` | 下の「Python」 |
| Node.js 20 | `apt_repository`、`apt` | 2026-04 にサポート終了。24（2028-04 まで）にする |
| Google Cloud SDK | `apt_repository`、`apt` | `google-cloud-cli-*` に改名され、古い名前はない。`cloud-build-local` は amd64 だけ［確認］ |
| MySQL、root のパスワード | `apt` の `debconf`、`service` | 24.04 でも同じ質問で設定できる［確認］ |
| Memcached、Redis | `apt`、`service` | |
| Docker、`docker` グループ | `apt_repository`、`apt`、`service`、`user` | |
| Cloud SQL Proxy | `download` | arm64 もある［確認］ |
| ngrok | `download`（展開） | URL に版がなく、ハッシュが変わる。`unpinned = true` にする |
| メモリ、ディスク、固定 IP、agent の転送 | なし | VM と SSH の側の設定。puyrig では扱わない |

## Python

どちらの方法も、汎用の項目だけで書ける。この例では uv を使う。

| | uv | deadsnakes の PPA |
| --- | --- | --- |
| 24.04 で入る版 | 3.8〜3.15［確認］ | 3.8〜3.11、3.13〜3.15。3.12 は Ubuntu のもの［確認］ |
| Debian | 同じ書き方で使える［推測］ | 使えない |
| 入る場所 | ユーザーごと（`~/.local`） | システム全体（`/usr/bin/python3.13`） |
| C 拡張のビルド | ヘッダーも一緒に入る［推測］ | `python3.13-dev` が別に要る |

uv では `uv python find` で入っているかがわかり、2 回目は何もしない［確認: uv 0.14.0 で 3.13］。サポートが終わった版（3.8〜3.10）は
この例では外す。要る人は `each` に足せばよい。

```toml
[vars]
login = "puyvisor"

# uv
[[step]]
download = "/usr/local/bin/uv"
url = "https://github.com/astral-sh/uv/releases/download/0.14.0/uv-{{uv_arch}}-unknown-linux-gnu.tar.gz"
sha256 = { amd64 = "5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9", arm64 = "8c02faed8eca1fba99194a9ee56c4795ff78d894bb28559cc2898257d7a88fef" }
extract = "uv-{{uv_arch}}-unknown-linux-gnu/uv"   # 書庫の中のこのファイル
vars = { uv_arch = { amd64 = "x86_64", arm64 = "aarch64" } }
mode = "0755"

[[step]]
shell = "uv python install {{item}}"
unless = "uv python find --managed-python --no-python-downloads {{item}}"
each = ["3.11", "3.12", "3.13", "3.14"]
run_as = "{{login}}"

# PPA を使うなら、上の 2 つの代わりに
# [[step]]
# ppa = "deadsnakes/ppa"
#
# [[step]]
# apt = ["python3.13", "python3.13-dev", "python3.13-venv"]
```

## そのほかの例

```toml
[[step]]
apt_repository = "docker"
uris = ["https://download.docker.com/linux/ubuntu"]
suites = ["{{codename}}"]
components = ["stable"]
key = "keys/docker.asc"        # 設定と一緒に置くファイル。URL と sha256 でもよい

[[step]]
apt = ["docker-ce", "docker-ce-cli", "containerd.io", "docker-buildx-plugin", "docker-compose-plugin"]

[[step]]
user = "{{login}}"
groups = ["docker"]

[[step]]
apt = ["mysql-server", "mysql-client"]
debconf = [
  { question = "mysql-server/root_password", type = "password", secret = "mysql_root" },
  { question = "mysql-server/root_password_again", type = "password", secret = "mysql_root" },
]

[[step]]
apt = ["google-cloud-cli-cloud-build-local"]
when = { arch = "amd64" }
```
