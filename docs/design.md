# puyrig の設計

> 状態: 2026-12-31 に合意し、実装中。できているのは、設定の検査、`--local` の `plan` と `apply`、5 章の項目すべて、SSH での複数台への
> 実行、秘密と sudo のパスワード、名前付きの作業。残りは [todo](todo/README.md) にある。実装しながら変えたことは [DECISIONS.md](reports/DECISIONS.md) に書き、
> ここも直す。

サーバーのあるべき状態を TOML に書くと、SSH の先または手元のマシンをそれに合わせる**汎用の**道具。Puy 0.4.0 の標準機能だけで書く。

何を入れるかは、すべて設定の側で決める。Docker、MySQL、Python のような製品の名前は、puyrig のコードに出てこない。最初の合格条件に
する開発環境は使い方の 1 つで、[dev-environment.md](dev-environment.md) に分けた。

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

図 1: `puyrig apply` の流れ。（1）〜（3）は終了コード。

```mermaid
sequenceDiagram
    autonumber
    actor U as 利用者
    participant C as 手元の puyrig
    participant S as 対象の sh<br/>（起動用スクリプト）
    participant A as 対象の puyrig<br/>（root で動く）

    U->>C: puyrig apply web1
    C->>C: 設定全体を検査
    Note over C: 間違いがあれば「ファイル:行」を示して終了（2）
    C->>C: 使う秘密を読む
    C->>S: ssh で接続（1 台につき 1 回だけ）
    Note over C,S: つながらなければ終了（3）
    S-->>C: OS と CPU の種類、実行ファイルの有無
    opt 同じ版の実行ファイルがまだない
        C->>S: 実行ファイル（約 4〜5 MB）
        S->>S: SHA-256 を照合して ~/.cache/puyrig に置く
    end
    S-->>C: sudo にパスワードが要るか
    opt 要る
        C->>U: 書いてあれば外から取り、なければ尋ねる（全台で 1 回）
        U-->>C: パスワード
        C->>S: 標準入力で渡す
    end
    S->>A: sudo で起動
    Note over C,A: ここからは同じ接続のまま、対象の puyrig と直接やり取り
    A-->>C: 起動した。OS、版、CPU などの情報
    C->>C: その情報で項目を組み立てて検査
    Note over C: 対象に合わないものがあれば、何も変えずに終了
    C->>A: 使う項目、ファイル、秘密だけを送る。「plan」か「apply」
    A->>A: ロックを取る（apply のとき）
    loop step を書いた順に
        A->>A: 確認 → 変更 → 再確認（図 2）
        A-->>C: 結果（変更なし / 変更した / 失敗）
        C-->>U: 表示（秘密は *** にする）
    end
    A->>A: 一時ファイルとロックを片付ける
    A-->>C: 終了
    C-->>U: ホストごとのまとめと終了コード
```

- 確認も変更も対象の中で行うので、項目が増えても通信の往復は増えない。`ControlMaster` に頼らず、Windows の Microsoft 版の `ssh`
  でも接続は 1 回で済む
- この流れは、Puy の試作と OpenSSH 9.6 で動いた［確認］。sudo のパスワードなし、あり、間違いの 3 通りと、2 回目に送付を省くこと、
  接続の失敗を試した
- 対象（Linux）に要るのは `sh`、coreutils、`gzip`（なければ圧縮せずに送る）、`sudo`（root で入るなら不要）、`apt` だけ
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

SSH 以外の経路（コンテナの中での実行、WinRM など）に対応するかは**未定**。最初の版では作らず、設定の書き方にも場所を用意しない。この
インターフェースに載るものなら、後から足せる。

`~/.ssh/config`、known_hosts、agent の扱いは利用者の設定のままにし、puyrig からは変えない。`BatchMode=yes` で呼び、初めて
つなぐホストや鍵のない場合は、「一度 `ssh ホスト` でつないでください」のように次の手を示して止まる。

### 対象の OS

| 対象 | 最初の版 | 将来 |
| --- | --- | --- |
| Debian、Ubuntu（x86_64、arm64。systemd のあるもの） | 対応 | |
| rpm 系の Linux（RHEL、Rocky、AlmaLinux、Fedora、Amazon Linux 2023。systemd のあるもの） | 始めに断る | **最初に広げる先**。`dnf` の項目を足す |
| そのほかの Linux（Alpine、Arch など） | 始めに断る | 予定なし |
| macOS、Windows | 始めに断る | **SSH で入れることを条件に対応する**。使える項目は OS ごとに違ってよい |

操作する側は、最初の版から Linux、macOS、Windows で動かす。

将来の対応で作り直しにならないよう、最初の版から次の形にしておく。

- **項目ごとに、対応する OS を持つ**。`apt` は Debian 系だけ、`file` や `command` はどこでも、のように。対象に合わない項目があれば、
  何も変えないうちに `ファイル:行` を示して止まる。`when = { os = "linux" }` で外した項目は数えない
- **OS に触る部分を、項目の判断から分ける**。所有者と権限、サービス、ユーザー、記録の置き場所は、OS ごとのユニットの裏に置く
  （puyvisor の `Platform` と同じ考え方）。判断と再確認の流れは共通にする
- **起動用スクリプトは、OS の種類ごとに替えられるようにする**。後の流れ（設定を送り、結果を受け取る）は共通にする
- 対象の事実に、最初から `os`（`linux`、`macos`、`windows`）と `family`（`debian`、`redhat`）を入れる。`family` は
  `/etc/os-release` の `ID` と `ID_LIKE` から決める。Fedora は `ID_LIKE` がなく、Amazon Linux は `fedora` なので［確認］、両方を見る

#### rpm 系の Linux

送り方も中での動かし方も Debian 系と同じで、足すのは項目だけで済む見込み。Rocky 9、AlmaLinux 10、Fedora 45、Amazon Linux 2023 の
コンテナ（x86_64）で、Puy の最小のプログラムが動き、`dnf` でパッケージを入れられた［確認］。

| | Debian 系との違い |
| --- | --- |
| パッケージ | `dnf` の項目。入っているかは `rpm -q --whatprovides` でわかり、別名（提供する機能の名前）でも引ける［確認］。`debconf` に当たるものはない |
| `.rpm` ファイル | `deb` と同じ考え方の `rpm` の項目 |
| リポジトリ | `dnf_repository` の項目。`/etc/yum.repos.d` の `.repo` ファイルと鍵。PPA に当たる COPR は、要るようになってから |
| SELinux | 置いたファイルに正しいラベルを付ける（`restorecon`）。付け忘れると、サービスから読めないことがある。enforcing の VM で確かめる |
| 名前 | 管理者のグループが `wheel`、Apache が `httpd` など。変数か `when = { family = "redhat" }` で分ける |
| 起動 | Amazon Linux のコンテナには `gzip` がなかった［確認］。なければ圧縮せずに送る |

CentOS 7 や Amazon Linux 2 のような、`dnf` のない古い版は対象にしない。

#### macOS と Windows

OS ごとに見込まれる違い［推測。試していない］:

| | macOS | Windows |
| --- | --- | --- |
| 起動 | Linux と同じ `sh`。`sha256sum` のない版では `shasum` を使う | OpenSSH サーバーの既定のシェルは `cmd.exe` で、`sh` がない。PowerShell 用のスクリプトが要る。接続を 1 回で済ませるため、ホストに `os = "windows"` と書いてもらう |
| 実行ファイルの受け取り | 同じ | PowerShell の標準入力でバイナリを壊さず受け取れるかが、最初に確かめる点。だめなら `scp` で送り、接続が 2 回になる |
| 権限 | `sudo` | `sudo` に頼らず、管理者のユーザーで入ってもらう |
| 所有者と `mode` | 同じ | `mode` は使えない。書いてあればエラーにし、黙って無視しない |
| `service` | launchd。systemd と考え方が違うので、同じ項目にするか分けるかは、そのとき決める | Windows のサービス |
| パッケージ | `brew`（root では動かないので `run_as` が要る） | `winget` |
| `shell` | `sh` | PowerShell。中身は共通にできないので、`when` で分ける |

Puy は macOS と Windows 向けにもビルドできる［確認: ビルドだけ］。どちらも gzip で約 4 MB。3 つ（macOS の 2 種類と Windows）を足すと配布物は
約 30 MB になる［推測］ので、埋め込むか、使うときに手元へ落とすかは、対応するときに決める。

## 3. 設定の形式

**選んだ案: TOML。書いた順に実行する `[[step]]` の並び。**

- 種類ごとの表（`[package]`、`[file]`）ではなく 1 つの並びにする。TOML では、別の名前の表どうしの順番に意味がなく、
  「リポジトリ → パッケージ → 設定 → サービス」の順を表せないため
- 1 つの `step` は、種類を表すキーをちょうど 1 つ持つ（下の例の `apt`、`file` など）

```toml
# puyrig.toml
[vars]
domain = "example.com"

[hosts.web1]                   # `ssh web1` でつながる名前。違うときは ssh = "..."
roles = ["base", "web"]
tags = ["web"]

[hosts.web2]
ssh = "deploy@192.0.2.12"
roles = ["base", "web"]
tags = ["web"]
vars = { domain = "www2.example.com" }
```

```toml
# roles/base.toml
[[step]]
apt = ["curl", "git", "unattended-upgrades"]

[[step]]
timezone = "Asia/Tokyo"

[[step]]
user = "{{item}}"
each = ["alice", "bob"]        # 値を変えて繰り返す
groups = ["sudo"]              # 足すだけ。ほかのグループからは外さない
authorized_keys = ["keys/{{item}}.pub"]
```

```toml
# roles/web.toml
[[step]]
ppa = "ondrej/nginx"
when = { distro = "ubuntu" }

[[step]]
apt = ["nginx"]

[[step]]
file = "/etc/nginx/conf.d/site.conf"
source = "files/site.conf"
template = true

[[step]]
service = "nginx"
enabled = true
running = true
restart_on = ["/etc/nginx/conf.d/site.conf"]

[[step]]
shell = "certbot certonly --webroot -w /var/www/html -d {{domain}} --non-interactive"
creates = "/etc/letsencrypt/live/{{domain}}"   # これか unless、only_if がないとエラー
```

### 許す範囲

| 機能 | 案 |
| --- | --- |
| 変数 | `{{名前}}`。ロール < `[vars]` < ホスト < コマンドラインの `--set` の順に強い。`step` の `vars` はそのどれよりも強い。未定義はエラー。`os`、`arch`、`distro`、`distro_version`、`codename` は対象から入る。シェルの `${...}` とぶつからない形にした |
| CPU ごとの値 | 変数の値や `sha256` に `{ amd64 = "...", arm64 = "..." }` と書くと、対象に合うほうを使う。`vars` は 1 つの `step` にも書ける |
| 条件 | `when` に、対象の事実か変数との一致だけ。`{ arch = "amd64" }`、`{ distro_version = ["24.04", "26.04"] }`。式は書けない |
| 繰り返し | `each` に書いた値ごとに、その `step` を繰り返す。値は文字列か表（`{{item.name}}`）。入れ子にはできない。検査の時点で全部展開できる |
| ホストの違い | `roles`、`vars`、`tags`。`host` には、そのホストの名前が入る。1 人だけの違いや顧客のホストは `puyrig.local.toml`（puyvisor と同じ形、`.gitignore` に入れる） |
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

図 2: `step` 1 つの流れ。

```mermaid
sequenceDiagram
    autonumber
    participant P as 対象の puyrig
    participant M as 対象のマシン<br/>（ファイル、apt、systemd など）
    participant R as 記録<br/>（state.json）

    P->>M: 確認: 今の状態を調べる
    M-->>P: 今の状態
    opt restart_on のあるサービス、展開した書庫
        P->>R: 前回のハッシュを読む
        R-->>P: ハッシュ
    end
    alt 設定と同じ
        Note over P: 「変更なし」として次の step へ
    else 違う（plan のとき）
        Note over P: 差分を示すだけで、次の step へ
    else 違う（apply のとき）
        P->>M: 変更する
        M-->>P: 終了
        P->>M: 再確認: もう一度調べる
        M-->>P: 変更後の状態
        alt 設定と同じになった
            P->>R: 必要ならハッシュを書く
            Note over P: 「変更した」として次の step へ
        else まだ違う、または変更に失敗
            Note over P: このホストはここで止まる（1）<br/>場所、理由、次にすることを示す
        end
    end
```

| 落とし穴 | 対策 |
| --- | --- |
| 失敗したダウンロードが空のファイルを残す | 隣に一時ファイルで落とし、SHA-256 を照合してから名前を変える |
| URL の版を上げても更新されない | 有無でなくハッシュで比べる。展開したものは、元の書庫と展開後のハッシュを記録して比べる |
| ハッシュが決まらない URL（ngrok の `stable`） | `sha256` がなければエラー。承知のうえなら `unpinned = true` と書き、あれば飛ばす |
| `gpg --dearmor` が 2 回目に失敗する | 使わない。鍵がテキスト形式なら、`Signed-By` にそのまま指定できる［確認: Docker と PPA］。対象に `gpg` も要らない。バイナリ形式の鍵は、拡張子を変えてそのまま置く［推測］ |
| `libz-dev` が未導入に見える | `dpkg-query` の `Provides` も見る。`zlib1g-dev` から引けた［確認］ |
| 再起動の前に失敗すると、次回は再起動されない | 下の「再起動」 |
| 条件を書き忘れたコマンド | 設定の検査でエラー。毎回動かしたいときは `always = true` と書かせ、結果にも「毎回実行」と出す |
| 条件の書き間違い | 再確認で、実行したのに `creates` や `unless` が満たされなければ失敗にする |
| 途中で止まった `dpkg` | 最初に `dpkg --audit` で見つけ、直すことを変更として示す |

何かを変えた `apply` では、最後に全部の項目をもう一度確かめる。後の項目に打ち消されたものがあれば失敗にする（D-03）。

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

## 5. 項目

**選んだ案: 汎用の項目だけを持つ。項目にないことは `command` で書き、よく使う組み合わせはロールにする。**

| 分類 | 項目 | 働き |
| --- | --- | --- |
| ファイル | `file` | 中身、所有者、権限。`source` か `content`。ひな形にもできる |
| | `block` | 既存のファイルの中に、印で囲んだ数行を保つ（`/etc/hosts` など）。`name` で見分ける |
| | `directory` | フォルダ。`source` があれば中身ごと送る |
| | `link` | シンボリックリンク |
| | `download` | URL から。ハッシュの照合、書庫の展開 |
| apt | `apt` | パッケージ。仮想パッケージも可。`debconf` で答えを先に渡せる |
| | `deb` | リポジトリにない `.deb` ファイル。URL か、設定と一緒に置いたファイルから |
| | `apt_repository` | 外部のリポジトリと署名鍵 |
| | `ppa` | Launchpad の PPA（Ubuntu だけ） |
| システム | `service` | systemd のユニットの登録、起動、自動起動、再起動。下の「systemd」 |
| | `user`、`group` | 所属するグループ、SSH の公開鍵 |
| | `timezone`、`locale` | |
| 任意 | `command`、`shell` | 条件付きの任意のコマンド |

- **apt の項目は、名前から apt とわかるようにする**。`packages` のように OS をまたぐ名前にしても、パッケージ名が OS ごとに違うので
  結局は使い分けになる。`dnf`、`rpm`、`dnf_repository` は、後から並べて足す
- **PPA は `add-apt-repository` を使わない**。鍵を Launchpad から取り、`.sources` ファイルを置く。`software-properties-common` を
  入れなくて済み、比べるのもファイルだけになる。24.04 でこの形の PPA を足し、パッケージを入れられた［確認］。Debian に使うと、何も
  変えないうちに止まる
- **`.deb` ファイルは `deb` の項目で入れる**。パッケージの名前と版を書いてもらい、入っている版と比べる。落とさなくても `plan` ができる

  ```toml
  [[step]]
  deb = "example-tool"
  version = "1.4.2"
  url = "https://example.com/example-tool_1.4.2_{{arch}}.deb"   # 手元のファイルなら source = "files/..."
  sha256 = { amd64 = "…", arm64 = "…" }
  ```

  - `dpkg -i` でなく `apt-get install ./ファイル` で入れる。`dpkg -i` は依存するパッケージを入れず、途中の状態で止まる［確認］
  - 書いた版より**新しいものが入っていれば「変更なし」**にする。入れた後に自分のリポジトリを足し、`apt` で上がっていくパッケージがあるため。
    古い版に戻すことはしない（`apt-get` も、既定では断る［確認］）
  - ハッシュに加えて、ファイルの中の名前と版が設定と同じかを、入れる前に確かめる
  - `source` のファイルなら版は省ける。ファイルから読む
- **`debconf` は `apt` の一部にする**。パスワードの値は `debconf-show` で伏せられ、今の値と比べられない［確認］。効くのは導入の前だけなので、
  「未導入なら設定してから入れる」とすれば比べなくて済む
- **pip、npm、uv、snap などの専用の項目は、最初は作らない**。「入っているか」を調べるコマンドがあれば、`shell` と `unless` で書ける。
  何度も書くことになったものから項目にする
- `cron`、`sysctl`、`logrotate` は、`*.d/` などに置く `file` で書ける
- パッケージの版の固定と「常に最新」は後に回す。既にある設定ファイルは残す（`--force-confold`）

### systemd

登録も状態も `service` 1 つで書く。自作のアプリなら、これだけで登録、自動起動、起動まで済む。

```toml
[[step]]
service = "app"                 # 拡張子がなければ .service。タイマーなどは "backup.timer"
unit = "files/app.service"      # /etc/systemd/system に置く。パッケージのユニットを使うなら書かない
template = true
enabled = true
running = true
restart_on = ["/etc/app/config.toml"]

[[step]]
service = "nginx"
override = "files/nginx-limits.conf"   # 元のユニットは変えず、nginx.service.d に足す
reload_on = ["/etc/nginx/conf.d/site.conf"]   # 再起動でなく reload で済むもの
running = true

[[step]]
service = "backup.service"      # タイマーから呼ばれるだけなので、起動も自動起動も書かない
unit = "files/backup.service"

[[step]]
service = "backup.timer"
unit = "files/backup.timer"
enabled = true
running = true
```

- `unit` と `override` の変更は、`restart_on` に書かなくても再起動の対象にする。`daemon-reload` も自動で行う（D-11）
- 置く前に `systemd-analyze verify` にかける。キーの綴りの間違いや、ないコマンドを見つけられる［確認］
- **起動した後、少し待ってもう一度状態を見る**。すぐに落ちるサービスでも、`systemctl start` は成功を返し、直後は `active` と
  出る［確認］。落ちていたら失敗にし、`journalctl` の終わりの行を示す
- `running = false` は止める、`enabled = false` は自動起動を外す。書かなければ、どちらにも触らない。`masked = true` もある
- `state = "absent"` は、止めて、自動起動を外してから、ユニットを消す。ファイルだけを消すと、動いたままのプロセスと切れたリンクが
  残る［確認］。消すのは `/etc/systemd/system` のものだけで、パッケージのユニットは消さない
- ユーザーごとのユニット（`systemctl --user`）は後に回す

作業（`tasks/`）では、`start`、`stop`、`restart`、`reload` を書ける。どれも、終わった後に同じ方法で状態を確かめる。

## 6. 状態の宣言と名前付きの作業

**選んだ案: どちらも `[[step]]` の並び。置き場所と、守る約束だけが違う。**

| | ロール `roles/NAME.toml` | 作業 `tasks/NAME.toml` |
| --- | --- | --- |
| 実行 | `puyrig apply` | `puyrig run NAME` |
| 約束 | 2 回目は「変更なし」 | 呼ぶたびに実行してよい |
| 条件のないコマンド | エラー | 書ける |
| 作業だけに書けるもの | なし | `start`、`stop`、`restart`、`reload`（例: `restart = "nginx"`）、`hosts`、`serial`、手元のコマンド `[[local]]` |

```toml
# tasks/deploy.toml
hosts = ["tag:web"]
serial = 1                     # 1 台ずつ。失敗したら残りには進まない

[[local]]                      # つなぐ前に、手元で 1 回だけ
command = ["npm", "run", "build"]

[[step]]
directory = "/srv/app"
source = "dist"
owner = "app"

[[step]]
restart = "app"
```

手元でビルドして送る形も、`[[local]]` なしでサーバーの側で `git pull` する形も書ける。`[[local]]` を最初にだけ許すのは、接続を 1 回に
保つため。

小さな設定では、`puyrig.toml` に直接 `[[step]]` を書ける。ファイル 1 つで済み、puyvisor から使うときに向く。

## 7. コマンド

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

## 8. 複数台

**100 台を同時に処理できることを目標にする。**

```
puyrig apply tag:web                  # 既定では 20 台ずつ並列
puyrig apply --all --parallel 100     # 100 台を同時に
puyrig apply --all --first 1          # まず 1 台。成功したら残り
```

- 1 台が終わるたびに次の 1 台を始める。`--parallel` は設定にも書ける
- 失敗した項目でそのホストは止まり、ほかのホストは続ける。`--max-failures N` で、失敗が N 台になったら新しいホストを始めない。
  `serial` のある作業は、失敗したら残りに進まない
- 失敗の表示には、項目の場所（`roles/web.toml:23`）、実行した内容、出力の終わり、次にすることを入れる
- 台数が多いときは、進み具合（終わった台数、実行中、失敗）だけを出す。最後に、**同じ結果のホストをまとめて**示す
  （「変更なし: 97 台」「`roles/web.toml:23` で失敗: web3、web8」）。ホストごとの全部の出力は、手元のファイルに残す
- ホストは `[hosts."web[01-60]"]` のように、番号の範囲でまとめて書ける

### 100 台のときの負荷

試作で、`sshd` を動かした 1 つのコンテナに 100 の接続を同時に張り、実行ファイルの送付、パスワードの要る `sudo`、起動までを
行った［確認］。100 のすべてが成功した。

| | 結果 |
| --- | --- |
| 手元の puyrig のメモリ（最大） | 約 25 MB。1 台でも 100 台でも変わらない |
| `ssh` のプロセス | 1 つ約 1.4 MB、100 で約 140 MB（共有分を割り振った値） |
| 対象の puyrig のメモリ | 約 5 MB |

合わせて約 170 MB。実装した後に測り直すと、合わせて約 190 MB（puyrig 約 55 MB、`ssh` 約 135 MB）だった。どちらも Linux で測った。Windows の `ssh` は
まだ測っていない。増やさないために、次の作りにする。

- 実行ファイルと送るファイルは、ホストごとに読み込まない。1 回だけ用意し、少しずつ読みながら送る
- 出力をメモリにためない。ファイルに書き、メモリに持つのは表示に使う終わりの 64 KB まで（100 台で約 6 MB）
- 対象の側も、ファイルのハッシュ、ダウンロード、展開は少しずつ読んで行う

Puy の軽いタスク（`TTask`）は 1 つのコアで動くが、手元の仕事はほとんどが待ち時間なので足りる。

メモリより先に詰まりそうなのは、次の 2 つ［推測］。

- **踏み台**。`sshd` は、認証の済んでいない接続が 10 を超えると一部を断る（既定の `MaxStartups 10:30:100`［確認: Ubuntu 24.04］）。全台が
  1 つの踏み台を通ると当たるおそれがあるので、認証中の接続は同時に 8 つまでにする。同じマシンの中での試作では、制限なしでも断られず、
  8 つに絞っても遅くならなかった［確認］。起動用スクリプトが動く前に切れたものは、何も変えていないので 2 回までつなぎ直す
- **パッケージの配布元と社内の回線**。100 台が同時に落とす量は puyrig では減らせない。`--parallel` で加減する

## 9. sudo と秘密

- 既定では、ログインしたユーザーから `sudo` で root になって動く。root で入るなら `sudo` は使わない。項目ごとの `run_as` で、ほかの
  ユーザーとして実行できる
- パスワードが要るかは対象で調べ、要るときだけ使う。標準入力で渡し、引数や環境変数には出さない［確認］
- Ubuntu 26.04 の `sudo` は別の実装（sudo-rs 0.2.13）で、`-k -n` と `-S -p` は使えるが、促す文字が `[sudo: 指定した文字] Password: ` に
  変わる［確認］。文字全体の一致では見分けない

```toml
[secrets]
db_password = { env = "DB_PASSWORD" }
api_token = { command = ["op", "read", "op://dev/api/token"] }
tls_key = { file = "secrets/tls.key" } # .gitignore に入れる
other = { prompt = true }
```

### sudo のパスワード

何も書かなければ、**最初に要るとわかったときに 1 回だけ尋ね、残りの全台に使う**。外から持ってくるなら、上の `[secrets]` に書いて指す。

```toml
# puyrig.local.toml（自分だけの設定）
[secrets]
sudo = { command = ["op", "read", "op://work/servers/password"] }   # 1Password、pass、Vault など何でも
# sudo = { env = "SUDO_PASSWORD" }                                  # CI など
# sudo = { command = ["pass", "servers/{{host}}"] }                 # ホストごとに違うとき

[sudo]
password = "sudo"

[hosts.db1]
sudo_password = "db_sudo"      # このホストだけ別の秘密
```

- `command` は 1 回だけ実行し、全台で使い回す。`{{host}}` があるときだけ、ホストごとに実行する
- **最初の 1 台でパスワードが通るまで、ほかのホストには送らない**。間違いを 100 台に送って、アカウントをロックさせないため。1 台に
  試すのも 1 回だけにする
- 最初の 1 台で通らなければ、全体を止める。通った後に別のホストで違っていれば、そのホストだけを失敗にする
- 尋ねられない場所（CI など）で、書いてもなければ、待たずに失敗にする
- 特定のパスワード管理ツールには対応せず、`command` で何でも呼べる形にする

### 秘密の扱い

- 値は手元で、使うときだけ読む。SSH の中を通し、対象ではメモリに持つだけで、状態の記録にも書かない
- コマンドには `env` か `stdin` で渡す。`shell` の文字列への埋め込みはエラーにする（`ps` で見えるため）
- 出力は、子プロセスのものも含めて値を `***` に置き換える。秘密を含むファイルの差分は「変わる」とだけ出す
- 残る弱点: base64 などに形を変えた値は隠せない

## 10. puyvisor から使う

`puyvisor.toml` の `copy` と `provision` で足り、puyvisor の変更は要らない。

```toml
[vms.web]
image = "ubuntu-24.04"
copy = ["./provision:provision"]             # `puyrig bundle provision` で作ったもの
provision = "cd provision && sudo ./apply"   # CPU に合う実行ファイルを選んで動かす
```

図 3: puyvisor から使うときの流れ。

```mermaid
sequenceDiagram
    autonumber
    actor U as 利用者
    participant C as 手元の puyrig
    participant V as puyvisor
    participant A as VM の中の puyrig

    U->>C: puyrig bundle provision
    C-->>U: 一式（Linux 用の実行ファイル、設定、起動用スクリプト）
    U->>V: puyvisor up
    V->>V: VM を作って起動
    V->>A: 一式を送り、sudo ./apply を実行
    A->>A: 検査してから、step を順に処理（図 2 と同じ）
    A-->>V: 終了コード
    V-->>U: 成功か失敗
```

`puyrig bundle` は、Windows や macOS の利用者が Linux 用の実行ファイルを用意する手間をなくすためのもの。VM を作った後は、
`puyrig apply web`（`ssh = "puyvisor-web"`）でもよい。

## 11. 要件について気付いたこと

1. **puyvisor の口は実装済み**。依頼では未実装とあるが、main に `puyvisor.toml`、`up`、`provision` が入っている（puyvisor の #34、
   決定 28〜30。課題 002 のファイルは消えている）
2. **puyvisor の `up` は、設定が変わっても自動ではやり直さない**（決定 30）。puyrig は冪等だが、反映には `puyvisor provision` が要る
3. **「続きから収束」は、途中の項目から再開することではない**と読んだ。毎回最初から確認し、済んだものを飛ばす
4. **Debian の合格条件がない**。24.04 の合格条件とは別に、Debian 12 と 13 で各項目を 2 回実行するテストを通してから「対応」と書く

## 12. 範囲

**最初の版**: 上に書いたもの全部。

**後に回す**: 「前回あって今はない項目」の警告、版の固定、ユーザーごとの systemd のユニット、暗号化した秘密のファイル、クラウドからのホスト一覧の取得、ロールの配布、
pip や npm などの専用の項目、`apply` の前の確認、rpm 系の Linux（この中で最初）、macOS と Windows（SSH で入れるもの）。

**未定**: SSH 以外の経路。

**作らない**: 常駐するエージェント、式のある設定の言語、SSH の実装。

### 進める順

1. 土台: 設定の読み込みと検査、`check`、`--local` の `plan` / `apply`、ファイルの項目、`command`
2. 残りの項目。項目ごとに 2 回実行するテストを付け、最後に[最初の例](dev-environment.md)を通す
3. SSH: 送付、sudo、複数台、秘密
4. 作業: `run`、`serial`
5. `bundle`、インストール用のスクリプト、リリース

SSH を 3 番目にするのは、方式の危ないところを試作で確かめ済みで、`--local` の上にそのまま載るため。

## 13. リポジトリの形とテスト

puyvisor にそろえる。

```
bin/puyrig.pas                 src/Puyrig.*.pas            tests/Puyrig.*_test.pas
examples/                      （そのまま動く設定の例。e2e でも使う）
docs/design.md                 docs/reports/               docs/todo/
install.sh, install.ps1        tests/e2e.sh                CLAUDE.md, README.md（英語）
```

`Cli` → `Config`（読み込みと検査）→ `Fleet`（並列と集計）→ `Remote`（1 台とのやり取り）→ `Transport`（`ssh`）→ `Agent`（対象の側）→ `Steps.*`（項目）→ `Platform`（OS に触る部分。最初は `Linux` だけ）。

- 単体テスト（Linux、macOS、Windows で動かす）: 設定の検査、差分、秘密の伏せ字、`dpkg` の出力の読み取り
- e2e: GitHub の runner（KVM）で puyvisor の VM を作り、Ubuntu 24.04、Debian 12、13 に 2 回実行し、2 回目を
  `plan --fail-on-change` で確かめる。再起動の直前に殺すなど、途中の失敗も試す
- arm64: GitHub の arm64 の runner で、同じ e2e を動かす［確認］
- 例の設定に、実在のホスト名、鍵、パスワードは入れない

## 確かめた方法と、まだ確かめていないこと

使い捨てのコンテナ（Ubuntu 24.04、26.04、Debian 13）と Puy 0.4.0 の試作で確かめた。**実際の VM やサーバーではまだ試していない。**
linux-arm64 の実行ファイルは、QEMU の
ユーザーモードで最小のものが動いた。その後、GitHub の arm64 の runner で `--local` の e2e が通った。

まだ確かめていないこと:

- Windows の `ssh`（Microsoft 版と Git 版）で、標準入力から約 5 MB を送れるか
- 実際のマシンでの systemd の扱い。コンテナの中の systemd 255 では、5 章の［確認］を試した
- 社内の証明書やプロキシのある環境での、対象からのダウンロード
- パスワードを画面に出さずに読むこと。Puy に専用の API は見つからず、`TConsole.WithRawMode` で作る見込み
- `--compress` した実行ファイル。普通は動くが、メモリから実行できない環境では `~/.cache` に展開しようとする。送る分には使わず、gzip にする
