# FRICTION

Puy 0.4.0（linux-x64）で `puyrig` を書いていて見つけた不具合、不足している API、書きにくい点。形式は
[puyvisor](https://github.com/tokibito/puyvisor) にそろえた。まとめと欲しい API の一覧は [REPORT.md](REPORT.md) にある。

- 種類: **不足** / **不具合** / **書きにくさ**
- 影響: 高（外部コマンドや大きな迂回が必要） / 中（迂回できるが手間か損失がある） / 低
- 再現コードはすべて 0.4.0 で動かした。`puy run ファイル` でそのまま試せる
- 前からある記録（puybox、puyvisor の `FRICTION.md`）と同じものは、番号だけを書く

| 番号 | 種類・影響 | 内容 |
| --- | --- | --- |
| F-01 | 不足・中 | TOML の値の行番号が取れない |
| F-02 | 不足・低 | ユーザーとグループの名前から番号を引けない |
| F-03 | 書きにくさ・低 | `TCommand.Input` が、`Spawn` では黙って無視される |

## F-01 不足・中: TOML の値の行番号が取れない

構文の間違いは `ETomlParseError.Line` でわかるが、読めた値やキーの行はわからない。`TToml.Deserialize` が未知のキーや型の違いを
示すときも、`/step/3/mode` のような場所だけになる。YAML にも同じ問題がある（puybox の F-12）。

```pascal
uses Puy.Toml, Puy.Serialization, System.SysUtils;
type
  TItem = record
    name: string;
  end;
  TDoc = record
    package: TArray<TItem>;
  end;
var Options := TSerialOptions.Default;
Options.UnknownKeys := TSerialUnknownKeys.ukError;
try
  TToml.Deserialize<TDoc>('[[package]]'#10'nmae = "b"'#10, Options);
except
  on E: Exception do
    WriteLn(E.Message); // => /package/0/nmae: unknown key "nmae"
end;
```

迂回: キーの行だけを数える読み取りを自作した（`src/Puyrig.Lines.pas`、約 280 行）。`TTomlValue` に `Line` があれば要らない。

## F-02 不足・低: ユーザーとグループの名前から番号を引けない

`TFile.SetOwner` は番号を取るが、名前から番号を引く API がない。`Puy.OS` でわかるのは自分のことだけ。`TCommand.User` は名前を
取れるので、中では引けているはず。

```pascal
uses Puy.OS, System.IOUtils;
WriteLn(GetCurrentUser.UserId);              // 自分の番号だけはわかる
// TFile.SetOwner('x', 'www-data', 'www-data') とは書けない
```

迂回: `getent` を呼ぶ（`src/Puyrig.Linux.pas` の `Lookup`）。

欲しい形: `TryGetUser(名前, out TUserInfo)` と、グループの同じもの。ホームのフォルダも要る（`run_as` の `HOME`）。

## F-03 書きにくさ・低: `TCommand.Input` が、`Spawn` では黙って無視される

`puy doc` には「`Spawn` では使わない」とあるが、組み合わせても警告も例外もない。子は親の標準入力を受け継ぐので、端末やパイプから
動かすと、入力を待って止まる。原因がわかりにくく、1 度はまった。

```pascal
uses Puy.Process, System.SysUtils;
var Child := TCommand.Create('cat').Input('hey').Stdout(TStdio.Pipe).Spawn;
var Buffer: TBytes;
SetLength(Buffer, 10);
WriteLn(Child.Stdout.Read(Buffer, 10)); // 0（標準入力が /dev/null のとき）。端末なら止まったまま
```

迂回: `Stdin(TStdio.Pipe)` にし、タスクで書いて閉じる（`src/Puyrig.Commands.pas` の `RunToTheEnd`）。
欲しい形: `Spawn` で例外にするか、`Input` を渡す。

## 前からある記録に、また当たったもの

- `Puy.Tasks`、`Puy.CommandLine`、`Puy.Toml`、`Puy.OS` に説明がなく、宣言だけを見て試した（puyvisor の F-03）
- `TCommandLine` にサブコマンドがない（puyvisor の F-02）。同じ `Parse` と `Dispatch` を、3 つ目のプログラムでも書いた
- `Exit(...)` でしか終わらない `while True` に E2001 が出る（puybox の F-17）

## 使ってみて問題がなかったもの

- `Puy.Toml`: 構文の間違いを行番号付きで示し、`mode = 0644` のような値も断る。表の順番が書いた順に保たれる
- `TFile.CreateNew` と `RenameFile`: 途中の状態を見せずにファイルを置き換えられた。リンクも同じ方法でできる
- `TFile.SetOwner`、`SetPermissions`、`GetInfo`: 所有者、権限、リンクを外部コマンドなしで扱えた（puybox の F-02 は解消済み）
- `TCommand.User`: ほかのユーザーとしての実行が 1 行で済む
- `TTask.Select` と `TTask.After`: 「コマンドが終わって 1 秒で、出力を読むのをやめる」を素直に書けた
- `KeyEquals`、`case` での文字列、三重引用符の文字列: 設定を読むコードとテストが短くなった
- `puy build --target`: Linux の上で、linux-arm64 と windows-x64 の実行ファイルができた
