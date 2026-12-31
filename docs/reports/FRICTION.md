# FRICTION

Puy 0.4.0（linux-x64）で `puyrig` を書いていて見つけた不具合、不足している API、書きにくい点。形式は
[puyvisor](https://github.com/tokibito/puyvisor) にそろえた。

- 種類: **不足** / **不具合** / **書きにくさ**
- 影響: 高（外部コマンドや大きな迂回が必要） / 中（迂回できるが手間か損失がある） / 低

| 番号 | 種類・影響 | 内容 |
| --- | --- | --- |
| F-01 | 不足・中 | TOML の値の行番号が取れない |
| F-02 | 不足・低 | ユーザーとグループの名前から番号を引けない |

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

`TFile.SetOwner` は番号を取るが、名前から番号を引く API がない。`TCommand.User` は名前を取れるので、中では引けているはず。
迂回: `getent` を呼ぶ。
