// Reads the items of a table in a configuration, and collects what is wrong with them
unit Puyrig.Fields;

interface

uses
  Puy.Toml,
  Puyrig.Lines,
  Puyrig.Platform;

type
  TProblems = class(TRefObject)
  private
    FTexts: TArray<string>;
  public
    // The same problem counts once, also when several hosts have it
    procedure Add(const FileName: string; Line: Integer; const Message: string);
    property Texts: TArray<string> read FTexts;
  end;

  // A TOML file of the project
  TSource = class(TRefObject)
  public
    // From the directory of the project, with `/`
    Name: string;
    Root: TTomlTable;
    Lines: TTomlLines;
    constructor Create(const AName, Text: string);
    // From what TTomlLines.Export gave
    constructor CreateFrom(const AName, Text: string; const Positions: TArray<string>);
  end;

  // What the steps for a target need, besides themselves
  TNeeds = class(TRefObject)
  public
    // Files and directories of the project
    Files: TArray<string>;
    Secrets: TArray<string>;
    procedure AddFile(const Name: string);
    procedure AddSecret(const Name: string);
  end;

  // What `{{name}}` stands for
  TScope = class(TRefObject)
  public
    Facts: TFacts;
    // Never changed: With makes a new one
    Variables: TTomlTable;
    // The value of `each`, or nil
    Item: TTomlValue;
    // The names of all there are
    Secrets: TArray<string>;
    // Shared by all that come from With_
    Needs: TNeeds;
    // The steps of a task, which may do the same each time
    IsTask: Boolean;
    // Commands on this computer before there is a target
    IsHere: Boolean;
    // Such commands come first, and may make files that are not there yet
    MayBeMade: Boolean;
    constructor Create(const AFacts: TFacts);
    function With_(const More: TTomlTable): TScope;
    // Raises EPuyrig for a name that is not there. UsesFacts becomes True if the result depends on the
    // target
    function Expand(const Text: string; var UsesFacts: Boolean): string;
    // The text of a value, which may be a table with one for each architecture
    function TextOf(const Value: TTomlValue; var UsesFacts: Boolean): string;
  private
    function Lookup(const Name, Member: string; var UsesFacts: Boolean): string;
  end;

  TNamedText = record
    Name: string;
    Text: string;
    // The name of a secret in place of the text, or empty
    Secret: string;
  end;

  TFields = class(TRefObject)
  private
    FTable: TTomlTable;
    FSource: TSource;
    FPath: TArray<string>;
    FScope: TScope;
    FProblems: TProblems;
    FUsed: TArray<string>;
    FUnsure: TArray<string>;
    // Of the last value
    FIsWrong: Boolean;
    function Take(const Key: string; out Value: TTomlValue): Boolean;
    function ReadSecret(const Path: TArray<string>; const Value: TTomlValue): TNamedText;
    function Convert(const Path: TArray<string>; const Value: TTomlValue): string;
  public
    constructor Create(
      const Table: TTomlTable;
      const Source: TSource;
      const Path: TArray<string>;
      const Scope: TScope;
      const Problems: TProblems
    );
    function Has(const Key: string): Boolean;
    // Empty when it is not there, or wrong
    function Text(const Key: string): string;
    // The same, but it has to be there
    function Needed(const Key: string): string;
    // An absolute path
    function PathText(const Key: string): string;
    function Flag(const Key: string; Default_: Boolean = False): Boolean;
    function Texts(const Key: string): TArray<string>;
    // Without filling in the variables
    function Verbatim(const Key: string): TArray<string>;
    function NamedTexts(const Key: string): TArray<TNamedText>;
    // A text, or a table such as { secret = "name" }
    function SecretOrText(const Key: string): TNamedText;
    // The tables of a list. Finish is up to the caller
    function Tables(const Key: string): TArray<TFields>;
    function Raw(const Key: string): TTomlValue;
    // One of Allowed, the first of them when it is not there
    function Choice(const Key: string; const Allowed: TArray<string>): string;
    // True if the text at Key depends on the target, which is not known yet
    function IsOpen(const Key: string): Boolean;
    // At the line of Key; at that of the table when Key is empty
    procedure Wrong(const Key, Message: string);
    // To call after the last item: names those that nobody asked for
    procedure Finish;
    function Line: Integer;
    property Scope: TScope read FScope;
    property Source: TSource read FSource;
    property Problems: TProblems read FProblems;
  end;

function IsVariableName(const Name: string): Boolean;
function JoinPath(const Path: TArray<string>; const Name: string): TArray<string>;

implementation

uses
  Puyrig.Common,
  System.RegularExpressions,
  System.SysUtils;

const
  Pattern = '\{\{\s*([A-Za-z_][A-Za-z0-9_]*)(?:\.([A-Za-z_][A-Za-z0-9_-]*))?\s*\}\}';

function IsVariableName(const Name: string): Boolean;
begin
  Result := TRegEx.IsMatch(Name, '^[A-Za-z_][A-Za-z0-9_]*$') and
      not Contains(FactNames + ['item'], Name);
end;

function JoinPath(const Path: TArray<string>; const Name: string): TArray<string>;
begin
  Result := Path + [Name];
end;

{ TProblems }

procedure TProblems.Add(const FileName: string; Line: Integer; const Message: string);
begin
  var Text := Format('%s:%d: %s', [FileName, Line, PlainText(Message)]);
  if not Contains(FTexts, Text) then
    FTexts := FTexts + [Text];
end;

{ TSource }

constructor TSource.Create(const AName, Text: string);
begin
  Name := AName;
  Root := TToml.Parse(Text);
  Lines := TTomlLines.Create(Text);
end;

constructor TSource.CreateFrom(
  const AName, Text: string;
  const Positions: TArray<string>
);
begin
  Name := AName;
  Root := TToml.Parse(Text);
  Lines := TTomlLines.CreateFrom(Positions);
end;

{ TNeeds }

procedure TNeeds.AddFile(const Name: string);
begin
  if not Contains(Files, Name) then
    Files := Files + [Name];
end;

procedure TNeeds.AddSecret(const Name: string);
begin
  if not Contains(Secrets, Name) then
    Secrets := Secrets + [Name];
end;

{ TScope }

constructor TScope.Create(const AFacts: TFacts);
begin
  Facts := AFacts;
  Variables := TTomlTable.Create;
  Needs := TNeeds.Create;
end;

function TScope.With_(const More: TTomlTable): TScope;
begin
  Result := TScope.Create(Facts);
  Result.Item := Item;
  Result.Secrets := Secrets;
  Result.Needs := Needs;
  Result.IsTask := IsTask;
  Result.IsHere := IsHere;
  Result.MayBeMade := MayBeMade;
  for var Pair in Variables do
    Result.Variables[Pair.Key] := Pair.Value;
  if More <> nil then
    for var Pair in More do
      Result.Variables[Pair.Key] := Pair.Value;
end;

function IsByArchitecture(const Table: TTomlTable): Boolean;
begin
  for var Pair in Table do
    if not Contains(Architectures, Pair.Key) or (Pair.Value.Kind = TTomlKind.tkTable) then
      Exit(False);
  Result := Table.Count > 0;
end;

function TScope.TextOf(const Value: TTomlValue; var UsesFacts: Boolean): string;
begin
  case Value.Kind of
    TTomlKind.tkString: Result := Expand(Value.AsString, UsesFacts);
    TTomlKind.tkInteger: Result := Value.AsInt64.ToString;
    TTomlKind.tkBoolean: Result := IfThen(Value.AsBoolean, 'true', 'false');
    TTomlKind.tkTable:
    begin
      var Table := Value.AsTable;
      if not IsByArchitecture(Table) then
        raise EPuyrig.Create(
          'expected a text, or a table such as { amd64 = "...", arm64 = "..." }'
        );
      UsesFacts := True;
      var Chosen: TTomlValue;
      if not Table.TryGetValue(Facts.Arch, Chosen) then
      begin
        if Facts.Known then
          raise EPuyrig.Create('there is no value for ' + Facts.Arch + ', which the target is');
        Chosen := Table.Pairs[0].Value;
      end;
      Result := TextOf(Chosen, UsesFacts);
    end;
  else
    raise EPuyrig.Create('expected a text but found ' + Value.KindName);
  end;
end;

function TScope.Lookup(const Name, Member: string; var UsesFacts: Boolean): string;
begin
  if Name = 'item' then
  begin
    if Item = nil then
      raise EPuyrig.Create('`{{item}}` has a value only in a step with `each`');
    if Member = '' then
      if Item.Kind = TTomlKind.tkTable then
        raise EPuyrig.Create('the values of `each` are tables: use `{{item.NAME}}`')
      else
        Exit(TextOf(Item, UsesFacts));
    var Value: TTomlValue;
    if (Item.Kind <> TTomlKind.tkTable) or not Item.AsTable.TryGetValue(Member, Value) then
      raise EPuyrig.Create('there is no `' + Member + '` in this value of `each`');
    Exit(TextOf(Value, UsesFacts));
  end;
  if Member <> '' then
    raise EPuyrig.Create('`{{' + Name + '.' + Member + '}}`: only `item` has parts');
  if Contains(FactNames, Name) then
  begin
    if IsHere then
      raise EPuyrig.Create(
        '`{{' + Name + '}}` is about a target; [[local]] runs once, before there is one'
      );
    UsesFacts := True;
    Exit(FactOf(Facts, Name));
  end;
  var Value: TTomlValue;
  if Variables.TryGetValue(Name, Value) then
    Exit(TextOf(Value, UsesFacts));
  var Names := FactNames;
  for var Pair in Variables do
    Names := Names + [Pair.Key];
  var Near := Nearest(Name, Names);
  raise EPuyrig.Create(
    'there is no variable `' + Name + '`' + IfThen(Near <> '', '; did you mean `' + Near + '`?')
  );
end;

function TScope.Expand(const Text: string; var UsesFacts: Boolean): string;
begin
  Result := '';
  var Position := 1;
  // Other uses of `{{`, such as `{{.Names}}` of Docker, stay as they are
  for var Match in TRegEx.Matches(Text, Pattern) do
  begin
    var Member := '';
    if Match.Groups.Count > 2 then
      Member := Match.Groups[2].Value;
    Result := Result + Text[Position..Match.Index - 1] +
        Lookup(Match.Groups[1].Value, Member, UsesFacts);
    Position := Match.Index + Match.Length;
  end;
  Result := Result + Text[Position..];
end;

{ TFields }

constructor TFields.Create(
  const Table: TTomlTable;
  const Source: TSource;
  const Path: TArray<string>;
  const Scope: TScope;
  const Problems: TProblems
);
begin
  FTable := Table;
  FSource := Source;
  FPath := Path;
  FScope := Scope;
  FProblems := Problems;
end;

function TFields.Take(const Key: string; out Value: TTomlValue): Boolean;
begin
  if not Contains(FUsed, Key) then
    FUsed := FUsed + [Key];
  Result := FTable.TryGetValue(Key, Value);
end;

function TFields.Has(const Key: string): Boolean;
begin
  var Value: TTomlValue;
  Result := Take(Key, Value);
end;

function TFields.Raw(const Key: string): TTomlValue;
begin
  if not Take(Key, Result) then
    Result := nil;
end;

function TFields.Line: Integer;
begin
  Result := FSource.Lines.Find(FPath);
end;

procedure TFields.Wrong(const Key, Message: string);
begin
  var Path := FPath;
  if Key <> '' then
    Path := Path + [Key];
  FProblems.Add(
    FSource.Name,
    FSource.Lines.Find(Path),
    IfThen(Key <> '', '`' + Key + '`: ') + Message
  );
end;

function TFields.Convert(const Path: TArray<string>; const Value: TTomlValue): string;
begin
  Result := '';
  FIsWrong := False;
  var UsesFacts := False;
  try
    if Value.Kind in [TTomlKind.tkInteger, TTomlKind.tkBoolean] then
      raise EPuyrig.Create('put the value in quotes: "' + FScope.TextOf(Value, UsesFacts) + '"');
    Result := FScope.TextOf(Value, UsesFacts);
  except
    on E: EPuyrig do
    begin
      FIsWrong := True;
      FProblems.Add(
        FSource.Name,
        FSource.Lines.Find(FPath + Path),
        '`' + string.Join('.', Path) + '`: ' + E.Message
      );
    end;
  end;
  if UsesFacts and not FScope.Facts.Known then
    FUnsure := FUnsure + [Path[0]];
end;

function TFields.Text(const Key: string): string;
begin
  var Value: TTomlValue;
  if not Take(Key, Value) then
    Exit('');
  Result := Convert([Key], Value);
end;

function TFields.Needed(const Key: string): string;
begin
  if not Has(Key) then
  begin
    Wrong('', '`' + Key + '` is missing');
    Exit('');
  end;
  Result := Text(Key);
  if (Result = '') and not FIsWrong then
    Wrong(Key, 'it is empty');
end;

function TFields.PathText(const Key: string): string;
begin
  var Value := Needed(Key);
  if (Value <> '') and not IsOpen(Key) and not Value.StartsWith('/') then
    Wrong(Key, 'write the whole path, from `/`');
  // `/etc/x/` and `/etc//x` are the same as `/etc/x`, also for the comparison of two steps
  while Value.Contains('//') do
    Value := Value.Replace('//', '/');
  if (Length(Value) > 1) and Value.EndsWith('/') then
    Value := Value.Substring(0, Length(Value) - 1);
  Result := Value;
end;

function TFields.Flag(const Key: string; Default_: Boolean = False): Boolean;
begin
  var Value: TTomlValue;
  Result := Default_;
  if not Take(Key, Value) then
    Exit;
  if Value.Kind = TTomlKind.tkBoolean then
    Result := Value.AsBoolean
  else
    Wrong(Key, 'use true or false, without quotes');
end;

function TFields.Texts(const Key: string): TArray<string>;
begin
  Result := nil;
  var Value: TTomlValue;
  if not Take(Key, Value) then
    Exit;
  if Value.Kind <> TTomlKind.tkArray then
  begin
    Wrong(Key, 'expected a list such as ["a", "b"]');
    Exit;
  end;
  var Index := 0;
  for var Item in Value.AsArray do
  begin
    Result := Result + [Convert([Key, Index.ToString], Item)];
    Inc(Index);
  end;
end;

function TFields.Verbatim(const Key: string): TArray<string>;
begin
  Result := nil;
  var Value: TTomlValue;
  if not Take(Key, Value) then
    Exit;
  if Value.Kind = TTomlKind.tkArray then
    for var Item in Value.AsArray do
      if Item.Kind = TTomlKind.tkString then
        Result := Result + [Item.AsString];
  if (Value.Kind <> TTomlKind.tkArray) or (Length(Result) <> Value.AsArray.Count) then
    Wrong(Key, 'expected a list such as ["a", "b"]');
end;

function TFields.NamedTexts(const Key: string): TArray<TNamedText>;
begin
  Result := nil;
  var Value: TTomlValue;
  if not Take(Key, Value) then
    Exit;
  if Value.Kind <> TTomlKind.tkTable then
  begin
    Wrong(Key, 'expected a table such as { NAME = "text" }');
    Exit;
  end;
  for var Pair in Value.AsTable do
  begin
    var Named := ReadSecret([Key, Pair.Key], Pair.Value);
    Named.Name := Pair.Key;
    Result := Result + [Named];
  end;
end;

function TFields.ReadSecret(
  const Path: TArray<string>;
  const Value: TTomlValue
): TNamedText;
begin
  Result := Default(TNamedText);
  var Name: TTomlValue;
  if (Value.Kind <> TTomlKind.tkTable) or not Value.AsTable.TryGetValue('secret', Name) then
  begin
    Result.Text := Convert(Path, Value);
    Exit;
  end;
  if Value.AsTable.Count > 1 then
    Wrong(Path[0], 'a secret has nothing but its name: { secret = "name" }');
  Result.Secret := Convert(Path + ['secret'], Name);
  if (Result.Secret <> '') and not Contains(FScope.Secrets, Result.Secret) then
    Wrong(
      Path[0],
      'there is no secret `' + Result.Secret + '`; add it below [secrets] in puyrig.toml'
    );
  if Result.Secret <> '' then
    FScope.Needs.AddSecret(Result.Secret);
end;

function TFields.SecretOrText(const Key: string): TNamedText;
begin
  var Value: TTomlValue;
  if Take(Key, Value) then
    Result := ReadSecret([Key], Value)
  else
    Result := Default(TNamedText);
end;

function TFields.Tables(const Key: string): TArray<TFields>;
begin
  Result := nil;
  var Value: TTomlValue;
  if not Take(Key, Value) then
    Exit;
  if Value.Kind = TTomlKind.tkArray then
  begin
    var Index := 0;
    for var Item in Value.AsArray do
    begin
      if Item.Kind = TTomlKind.tkTable then
        Result := Result +
            [
              TFields.Create(
                Item.AsTable,
                FSource,
                FPath + [Key, Index.ToString],
                FScope,
                FProblems
              )
            ];
      Inc(Index);
    end;
    if Length(Result) = Index then
      Exit;
  end;
  Wrong(Key, 'expected a list of tables such as [{ NAME = "text" }]');
end;

function TFields.Choice(const Key: string; const Allowed: TArray<string>): string;
begin
  Result := Allowed[0];
  if not Has(Key) then
    Exit;
  var Value := Text(Key);
  if Contains(Allowed, Value) or IsOpen(Key) then
    Result := Value
  else
    Wrong(Key, 'use "' + string.Join('" or "', Allowed) + '"');
end;

function TFields.IsOpen(const Key: string): Boolean;
begin
  Result := Contains(FUnsure, Key);
end;

procedure TFields.Finish;
begin
  for var Pair in FTable do
    if not Contains(FUsed, Pair.Key) then
    begin
      var Near := Nearest(Pair.Key, FUsed);
      Wrong(
        Pair.Key,
        'there is no such item here' +
            IfThen(
              Near <> '',
              '; did you mean `' + Near + '`?',
              '. There are: ' + string.Join(', ', FUsed)
            )
      );
    end;
end;

end.
