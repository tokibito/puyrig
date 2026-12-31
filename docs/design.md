# puyrig の設計案

> 状態: **案（未合意）**。実装はまだない。合意したら、ここを「今の作り」に書き直し、選んだ理由は puyvisor、puybox と同じ
> `docs/reports/DECISIONS.md` に移す。

サーバーのあるべき状態を TOML に書くと、SSH の先または手元のマシンをそれに合わせる道具。Puy 0.4.0 の標準機能だけで書く。

文中の印: **［確認］** は 2026-12-31 に試して確かめたこと（方法は末尾）。**［推測］** はまだ試していないこと。

## 1. 狙い

| 道具 | よいところ | puyrig が変えるところ |
| --- | --- | --- |
| Ansible | 冪等なモジュール、dry-run、普及度 | 対象の Python も、手元の Python も要らない。操作する側が Windows でもそのまま動く。YAML と Jinja2 の組み合わせより書き方を絞り、間違いを実行前に見つける |
| Fabric | 名前付きの作業を手軽に書ける | 作業の中でも冪等な項目を使える |
| pyinfra | エージェントなしで速い。Python で書ける | 手元の Python が要らない。設定がデータなので、対象に触らずに検査できる |
| mitamae | 単体の実行ファイルで、対象の中だけで動く | SSH での実行、複数台、名前付きの作業まで 1 つに入る |

項目の数や対応する OS の広さでは勝てないので、目指さない。次の 3 つで選ばれる道具にする。

1. **置くだけで動く**。両側とも単体の実行ファイル 1 つ
2. **冪等でない書き方を、実行する前に断る**（条件のない任意のコマンド、照合しないダウンロード）
3. **途中で失敗しても、取りこぼさない**（再起動の忘れ、壊れたファイルの放置）

## 2. 実行方式

**選んだ案: 単体の実行ファイルを対象に送り、中で動かす。SSH の接続は 1 台につき 1 回だけ。**

```
手元の puyrig ── ssh ホスト 'sh -c 起動用の短いスクリプト'
  ← OS と CPU の種類、送付済みかどうか
  → 実行ファイル（なければ。gzip で約 4〜5 MB、SHA-256 で照合）
  ← sudo にパスワードが要るか
  → パスワード（要るときだけ）
  ← 起動した
  → 設定、送るファイル、秘密、「plan」か「apply」
  ← 1 項目ごとの結果
```

- 確認も変更も対象の中で行うので、項目が増えても通信の往復は増えない。`ControlMaster` に頼らず、Windows の Microsoft 版の `ssh`
  でも接続は 1 回で済む
- この流れは、Puy の試作と OpenSSH 9.6 で動いた［確認］。sudo のパスワードなし、あり、間違いの 3 通りと、2 回目に送付を省くこと、
  接続の失敗を試した
- 対象に要るのは `sh`、coreutils、`gzip`、`sudo`（root で入るなら不要）、`apt` だけ
- 実行ファイルは、対象のログインユーザーの `~/.cache/puyrig/ハッシュ` に置く。手元と対象が必ず同じ版になり、版の食い違いを
  考えなくてよい
- 手元の実行ファイルに、linux-x64 と linux-arm64 の分を埋め込む。埋め込みは `puy.toml` の `resources` でできる［確認］。
  配布物は約 20 MB になる［推測: 本体約 10 MB と、4〜5 MB を 2 つ］
- **対象の中だけでの実行（`--local`）も同じコードを通る**。SSH の実行は「一式を送って、中でローカル実行する」と同じこと。puyvisor
  から使うときと、普段使うときで動きが変わらない
- 途中で SSH が切れたら、対象の側は実行中の項目を終えてから止まる。`dpkg` を途中で殺さないため
- 同じ対象への同時実行は、対象の側のロックで断る

| ほかの案 | 見送った理由 |
| --- | --- |
| SSH でコマンドを 1 つずつ打つ（Fabric、pyinfra） | 項目の数だけ往復する。Windows で接続を使い回せないと特に遅い。シェルの引用符と権限の扱いも難しい |
| 2 つの組み合わせ | 同じ項目に 2 通りの実装が要る |
| 実行ファイルを対象が GitHub から落とす | 外に出られないサーバーで使えない。開発中の版を試しにくい |

### 失敗の区別

`ssh` の終了コード 255 は、対象のコマンドが 255 で終わったときと見分けられない。起動用スクリプトの最初の 1 行が届いたかどうかで、
「つながらなかった」と「対象で失敗した」を分ける。

### 接続部分の分離

「ホスト名を渡すと、双方向のストリームと終了の結果が返る」だけのインターフェースにする。将来 SSH を自前で持つ場合も、替えるのは
ここだけになる。`ssh` では満たせない要件は、今のところ見つかっていない。

`~/.ssh/config`、known_hosts、agent の扱いは利用者の設定のままにし、puyrig からは変えない。`BatchMode=yes` で呼び、初めて
つなぐホストや鍵のない場合は、「一度 `ssh ホスト` でつないでください」のように次の手を示して止まる。

## 3. 設定の形式

**選んだ案: TOML。書いた順に実行する `[[step]]` の並び。**

- 種類ごとの表（`[package]`、`[file]`）ではなく 1 つの並びにする。TOML では、別の名前の表どうしの順番に意味がなく、
  「リポジトリ → パッケージ → 設定 → サービス」の順を表せないため
- 1 つの `step` は、種類を表すキーをちょうど 1 つ持つ（下の例の `packages`、`file` など）

```toml
# puyrig.toml
[vars]
login = "vagrant"

[hosts.dev]                    # `ssh dev` でつながる名前。違うときは ssh = "..."
roles = ["dev"]

[hosts.box]
ssh = "puyvisor-box"
roles = ["dev"]
vars = { login = "puyvisor" }
```

```toml
# roles/dev.toml
[[step]]
packages = ["curl", "git", "build-essential", "libz-dev"]

[[step]]
apt_repository = "docker"
uris = ["https://download.docker.com/linux/ubuntu"]
suites = ["noble"]
components = ["stable"]
key = "keys/docker.asc"        # 設定と一緒に置くファイル。URL と sha256 でもよい

[[step]]
packages = ["docker-ce", "docker-ce-cli", "containerd.io"]

[[step]]
user = "{{login}}"
groups = ["docker"]            # 足すだけ。ほかのグループからは外さない

[[step]]
packages = ["mysql-server"]
debconf = [
  { question = "mysql-server/root_password", type = "password", secret = "mysql_root" },
  { question = "mysql-server/root_password_again", type = "password", secret = "mysql_root" },
]

[[step]]
file = "/etc/mysql/mysql.conf.d/90-dev.cnf"
source = "files/90-dev.cnf"

[[step]]
service = "mysql"
enabled = true
running = true
restart_on = ["/etc/mysql/mysql.conf.d/90-dev.cnf"]

[[step]]
download = "/usr/local/bin/cloud-sql-proxy"
url = "https://storage.googleapis.com/cloud-sql-connectors/cloud-sql-proxy/v2.11.0/cloud-sql-proxy.linux.{{arch}}"
sha256 = { amd64 = "…", arm64 = "…" }
mode = "0755"

[[step]]
packages = ["google-cloud-cli-cloud-build-local"]
when = { arch = "amd64" }      # arm64 の配布がない

[[step]]
shell = "corepack enable"
creates = "/usr/bin/pnpm"      # これか unless、only_if がないとエラー
```

### 許す範囲

| 機能 | 案 |
| --- | --- |
| 変数 | `{{名前}}`。`[vars]` < ロール < ホスト < コマンドラインの `--set` の順に強い。未定義はエラー。`arch`、`distro`、`version`、`codename` は対象から入る。シェルの `${...}` とぶつからない形にした |
| 条件 | `when` に、対象の事実か変数との一致だけ。`{ arch = "amd64" }`、`{ version = ["24.04", "26.04"] }`。式は書けない |
| 繰り返し | 構文は持たない。`packages` などは配列で書ける |
| ホストの違い | `roles`、`vars`、`tags`。1 人だけの違いや顧客のホストは `puyrig.local.toml`（puyvisor と同じ形、`.gitignore` に入れる） |
| ファイルのひな形 | `template = true` のファイルだけ `{{名前}}` を置き換える |

これで足りなくなったら、構文を足す前に「任意のコマンド」で書けるかを見る。言語になってしまうと、実行前の検査ができなくなる。

| ほかの案 | 見送った理由 |
| --- | --- |
| YAML | 並びは TOML より短く書け、Ansible に近い。ただし `mode: 0644` や `3.10` が数として読まれて意味が変わる。Puy の YAML では書かれたままの文字も行番号も取れない（puybox の D-14、F-12）。puyvisor も TOML（決定 28） |
| Puy のコード | 変数も繰り返しも型の検査も手に入る。ただし利用者の PC にも Puy が要り、コードを動かすまで何が起きるかわからない。部下が使うには Object Pascal を覚えることになる |

### 書き間違いの検査

対象につなぐ前に、選んだホストだけでなく**設定全体**を検査し、見つかった間違いをまとめて `ファイル:行` で示す。未知のキー、型の違い、未定義の
変数、ないファイル、条件のないコマンド、照合のないダウンロードが対象。

Puy の TOML は、構文の間違いには行番号を付けるが、未知のキーや型の違いには `/package/0/nmae` のような場所しか出さない［確認］。
行を示すために、`[[step]]` とキーの行を数える小さな読み取りを自作する。

## 4. 冪等の作り

すべての項目が同じ 3 段階を通る。

1. **確認**: 今の状態を調べ、変わる点を求める（`plan` はここまで）
2. **変更**: 違うときだけ
3. **再確認**: もう一度調べ、まだ違えば失敗にする。「2 回目に変更なし」にならない項目を、1 回目で見つけるため

| 落とし穴 | 対策 |
| --- | --- |
| 失敗したダウンロードが空のファイルを残す | 隣に一時ファイルで落とし、SHA-256 を照合してから名前を変える |
| URL の版を上げても更新されない | 有無でなくハッシュで比べる。展開したものは、元の書庫と展開後のハッシュを記録して比べる |
| ハッシュが決まらない URL（ngrok の `stable`） | `sha256` がなければエラー。承知のうえなら `unpinned = true` と書き、あれば飛ばす |
| `gpg --dearmor` が 2 回目に失敗する | 使わない。Google、NodeSource、Docker、deadsnakes の鍵はどれもテキスト形式で配られ、`Signed-By` にそのまま指定できる［確認: 4 つの形式と、Docker の鍵での `apt-get update`］。`gpg` も要らない |
| `libz-dev` が未導入に見える | `dpkg-query` の `Provides` も見る。`zlib1g-dev` から引けた［確認］ |
| 再起動の前に失敗すると、次回は再起動されない | 下の「再起動」 |
| 条件を書き忘れたコマンド | 設定の検査でエラー。毎回動かしたいときは `always = true` と書かせ、結果にも「毎回実行」と出す |
| 条件の書き間違い | 再確認で、実行したのに `creates` や `unless` が満たされなければ失敗にする |
| 途中で止まった `dpkg` | 最初に `dpkg --audit` で見つけ、直すことを変更として示す |

### 再起動

`restart_on` に書いたファイルのハッシュを、**そのサービスを最後に再起動したときの値として**対象に記録する。今のファイルと違えば
再起動する。「今回変えたかどうか」では判断しないので、間で失敗しても、手で書き換えられても取りこぼさない。

記録がまだないサービス（既存のサーバーに初めて使うとき）は、反映済みかわからないので 1 回再起動する。`plan` に理由付きで出る。

| ほかの案 | 見送った理由 |
| --- | --- |
| Ansible の handler（変えたら最後に通知） | 依頼にある落とし穴そのもの |
| 「再起動待ち」の印を先に書く | 取りこぼしは防げるが、手での変更に気付けない |
| ファイルの時刻とサービスの起動時刻を比べる | 記録が要らないが、時計のずれや、中身が同じ書き直しに弱い |

### 対象に残すもの

`/var/lib/puyrig/state.json`（root だけが読める）に、再起動の記録と展開した書庫の記録だけを置く。ほかの項目は毎回実物を見る。
消しても壊れず、再起動や展開が 1 回余分に起きるだけにする。

### 削除

`state = "absent"` と書いた項目を消す。`step` を設定から消しても、対象のものは消えない（README に明記する）。自動で消すと、手で入れたものや
ほかの人の設定まで巻き込むおそれがある。`user` を消してもホームは残す。「前回あって今はない項目」の警告は後に回す。

### 最初の版の項目

`packages`（`debconf` を含む）、`apt_repository`、`file`、`directory`、`link`、`download`（展開を含む）、`service`、`user`、`group`、
`timezone`、`locale`、`command` / `shell`。

- **debconf は `packages` の一部にする**。値はパスワードだと `debconf-show` で伏せられ、今の値と比べられない［確認］。一方、効くのは
  導入の前だけなので、「未導入なら設定してから入れる」とすれば比べなくて済む。MySQL の root のパスワードは 24.04 でもこの方法で
  設定できた［確認］
- **タイムゾーンとロケールは専用にする**。任意のコマンドでも書けるが、条件（`/etc/localtime` のリンク先など）を毎回書くことになる
- パッケージの版の固定と「常に最新」は後に回す。既にある設定ファイルは残す（`--force-confold`）
- 「ファイルの中の 1 行だけ」を変える項目は持たない。`*.d/` に別ファイルで置くことを勧める

## 5. 状態の宣言と名前付きの作業

**選んだ案: どちらも `[[step]]` の並び。置き場所と、守る約束だけが違う。**

| | ロール `roles/NAME.toml` | 作業 `tasks/NAME.toml` |
| --- | --- | --- |
| 実行 | `puyrig apply` | `puyrig run NAME` |
| 約束 | 2 回目は「変更なし」 | 呼ぶたびに実行してよい |
| 条件のないコマンド | エラー | 書ける |
| 専用の項目 | なし | `restart = "nginx"`、`hosts`、`serial` |

```toml
# tasks/deploy.toml
hosts = ["tag:web"]
serial = 1                     # 1 台ずつ。失敗したら残りには進まない

[[step]]
shell = "git pull --ff-only && npm ci"
dir = "/srv/app"
run_as = "app"

[[step]]
restart = "app"
```

小さな設定では、`puyrig.toml` に直接 `[[step]]` を書ける。ファイル 1 つで済み、puyvisor から使うときに向く。

## 6. コマンド

| コマンド | 働き |
| --- | --- |
| `puyrig check` | 設定だけを検査する。どこにもつながない |
| `puyrig plan [HOST...]` | 何が変わるかを差分付きで示す |
| `puyrig apply [HOST...]` | 合わせる |
| `puyrig run TASK [HOST...]` | 名前付きの作業を実行する |
| `puyrig hosts` | ホスト、ロール、タグの一覧 |
| `puyrig bundle DIR` | 対象の中だけで動かす一式（実行ファイル、設定、起動用スクリプト）を書き出す |

- `HOST` には名前か `tag:web`。省くと、ホストが 1 台ならそれ、複数なら `plan` は全部、`apply` は `--all` を求めて止まる
- `--local [ROLE...]` は、SSH を使わずこのマシンに実行する
- `apply` は確認を求めずに進む。先に見たいときは `plan`

終了コード: 0 成功、1 対象での失敗、2 使い方か設定の間違い、3 つながらなかったホストがある（1 と両方なら 1）、
4 `plan --fail-on-change` で変更があった。4 は、2 回目が「変更なし」であることを CI で確かめるために使う。

`plan` には限界がある。まだ足していないリポジトリのパッケージの版や、まだ入っていないサービスの状態は、前の項目を実行するまで
わからない。推測で埋めず「前の項目の後で決まる」と示す。`unless` と `only_if` のコマンドは `plan` でも実行するので、何も変えない
ものを書く約束にする。

## 7. 複数台

- 既定で 5 台まで並列。出力はホストごとにまとめ、最後に台数と結果の表を出す
- 失敗した項目でそのホストは止まり、ほかのホストは続ける。`serial` のある作業は、失敗したら残りに進まない
- 失敗の表示には、項目の場所（`roles/dev.toml:23`）、実行した内容、出力の終わり、次にすることを入れる

## 8. sudo と秘密

- 既定では、ログインしたユーザーから `sudo` で root になって動く。root で入るなら `sudo` は使わない。項目ごとの `run_as` で、ほかの
  ユーザーとして実行できる
- パスワードが要るかは対象で調べ、要るときだけ、最初に 1 回尋ねる。標準入力で渡し、引数や環境変数には出さない［確認］
- Ubuntu 26.04 の `sudo` は別の実装（sudo-rs 0.2.13）で、`-k -n` と `-S -p` は使えるが、促す文字が `[sudo: 指定した文字] Password: ` に
  変わる［確認］。文字全体の一致では見分けない

```toml
[secrets]
mysql_root = { env = "MYSQL_ROOT_PASSWORD" }
api_token = { command = ["op", "read", "op://dev/api/token"] }
db = { file = "secrets/db.txt" }       # .gitignore に入れる
other = { prompt = true }
```

- 値は手元で、使うときだけ読む。SSH の中を通し、対象ではメモリに持つだけで、状態の記録にも書かない
- コマンドには `env` か `stdin` で渡す。`shell` の文字列への埋め込みはエラーにする（`ps` で見えるため）
- 出力は、子プロセスのものも含めて値を `***` に置き換える。秘密を含むファイルの差分は「変わる」とだけ出す
- 残る弱点: base64 などに形を変えた値は隠せない

## 9. puyvisor から使う

`puyvisor.toml` の `copy` と `provision` で足り、puyvisor の変更は要らない。

```toml
[vms.dev]
image = "ubuntu-24.04"
copy = ["./provision:provision"]             # `puyrig bundle provision` で作ったもの
provision = "cd provision && sudo ./apply"   # CPU に合う実行ファイルを選んで動かす
```

`puyrig bundle` は、Windows や macOS の利用者が Linux 用の実行ファイルを用意する手間をなくすためのもの。VM を作った後は、
`puyrig apply box`（`ssh = "puyvisor-box"`）でもよい。

## 10. 要件について気付いたこと

1. **puyvisor の口は実装済み**。依頼では未実装とあるが、main に `puyvisor.toml`、`up`、`provision` が入っている（puyvisor の #34、
   決定 28〜30。課題 002 のファイルは消えている）
2. **puyvisor の `up` は、設定が変わっても自動ではやり直さない**（決定 30）。puyrig は冪等だが、反映には `puyvisor provision` が要る
3. **「続きから収束」は、途中の項目から再開することではない**と読んだ。毎回最初から確認し、済んだものを飛ばす
4. **Debian の合格条件がない**。24.04 の合格条件とは別に、Debian 12 と 13 で各項目を 2 回実行するテストを通してから「対応」と書く

### Vagrantfile を 24.04 に移すとき

| 元の内容 | 24.04 で |
| --- | --- |
| Python 3.8、3.9 | サポート終了（2024-10、2025-10）。deadsnakes には残っている［確認］ |
| Python 3.10 | 2026-10 にサポート終了 |
| Python 3.11 | deadsnakes にある（2027-10 まで）［確認］ |
| Python 3.12 | Ubuntu のもの。deadsnakes の noble 用にはない［確認］ |
| Python 3.13、3.14、3.15 | deadsnakes にある。amd64 と arm64 の両方［確認］ |
| Node.js 20 | 2026-04 に終了。24（2028-04 まで）か 26（2029-04 まで） |
| `google-cloud-sdk-*` | `google-cloud-cli-*` に改名。古い名前はもうない［確認］。`cloud-build-local` は amd64 だけ［確認］ |
| Cloud SQL Proxy 2.11.0 | arm64 もある［確認］。ハッシュを書き、版を上げられる形にする |
| `libz-dev` ほか | 残りのパッケージはすべて 24.04 にある（amd64）［確認］ |
| `private_network`、メモリ、ディスク | puyvisor の側。puyrig では扱わない |
| ユーザー `vagrant` | 変数 `login` にする |

## 11. 範囲

**最初の版**: 上に書いたもの全部。

**後に回す**: 「前回あって今はない項目」の警告、版の固定、暗号化した秘密のファイル、クラウドからのホスト一覧の取得、ロールの配布、
手元で動く項目（ビルドして送るなど）、`apply` の前の確認、Debian と Ubuntu 以外。

**作らない**: 常駐するエージェント、式のある設定の言語、SSH の実装。

### 進める順

1. 土台: 設定の読み込みと検査、`check`、`--local` の `plan` / `apply`、`file`、`directory`、`link`、`command`
2. 合格条件の項目: 残り全部。使い捨ての Ubuntu 24.04 で、Vagrantfile 相当を 2 回実行する
3. SSH: 送付、sudo、複数台、秘密
4. 作業: `run`、`serial`
5. `bundle`、インストール用のスクリプト、リリース

SSH を 3 番目にするのは、方式の危ないところを試作で確かめ済みで、`--local` の上にそのまま載るため。

## 12. リポジトリの形とテスト

puyvisor にそろえる。

```
bin/puyrig.pas                 src/Puyrig.*.pas            tests/Puyrig.*_test.pas
docs/design.md                 docs/reports/               docs/todo/
install.sh, install.ps1        tests/e2e.sh                CLAUDE.md, README.md（英語）
```

`Cli` → `Config`（読み込みと検査）→ `Hosts`（並列と集計）→ `Transport`（`ssh`）→ `Agent`（対象の側）→ `Steps.*`（項目）。

- 単体テスト: 設定の検査、差分、秘密の伏せ字、`dpkg` の出力の読み取り
- e2e: GitHub の runner（KVM）で puyvisor の VM を作り、Ubuntu 24.04、Debian 12、13 に 2 回実行し、2 回目を
  `plan --fail-on-change` で確かめる。再起動の直前に殺すなど、途中の失敗も試す
- arm64: GitHub の arm64 の runner（使い捨ての VM）で `--local` を実行する［推測］
- 例の設定に、実在のホスト名、鍵、パスワードは入れない

## 確かめた方法と、まだ確かめていないこと

使い捨てのコンテナ（Ubuntu 24.04、26.04、Debian 13）と Puy 0.4.0 の試作で確かめた。**実際の VM やサーバーではまだ試していない。**
パッケージの有無は、各リポジトリの一覧を直接読んだ。サポート期限は endoflife.date による。linux-arm64 の実行ファイルは、QEMU の
ユーザーモードで最小のものが動いた。

まだ確かめていないこと:

- 本物の arm64 での実行。Windows の `ssh`（Microsoft 版と Git 版）で、標準入力から約 5 MB を送れるか
- systemd のあるマシンでのサービスの扱い（コンテナに systemd がなかった）
- 社内の証明書やプロキシのある環境での、対象からのダウンロード
- パスワードを画面に出さずに読むこと。Puy に専用の API は見つからず、`TConsole.WithRawMode` で作る見込み
- `--compress` した実行ファイル。普通は動くが、メモリから実行できない環境では `~/.cache` に展開しようとする。送る分には使わず、gzip にする
