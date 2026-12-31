// The lines of the keys of a TOML file, which Puy.Toml does not tell (docs/reports/FRICTION.md F-01)
unit Puyrig.Lines;

interface

uses
  System.Generics.Collections;

type
  // Only for a text that Puy.Toml has parsed: it does not look for errors
  TTomlLines = class(TRefObject)
  private
    FText: string;
    FPosition: Integer;
    FLine: Integer;
    FLines: TDictionary<string, Integer>;
    FCounts: TDictionary<string, Integer>;
    function Peek(Offset: Integer = 0): Char;
    procedure Advance(Count: Integer = 1);
    procedure SkipBlank(NewLines: Boolean);
    procedure SkipText;
    function ReadKey(const Prefix: string): string;
    procedure ReadValue(const Path: string);
    procedure ReadPair(const Prefix: string);
    procedure ReadHeader(out Path: string);
    procedure Note(const Path: string; Line: Integer);
    procedure Scan;
  public
    constructor Create(const Text: string);
    constructor CreateFrom(const Positions: TArray<string>);
    destructor Destroy; override;
    // Of the names of tables and keys, and the numbers from 0 of the items of arrays, from the outside
    // to the inside. The line of what is around it if there is no such key
    function Find(const Path: TArray<string>): Integer;
    // All that is below Name, to use without the text
    function Export(const Name: string): TArray<string>;
  end;

implementation

uses
  System.SysUtils;

const
  // Not in a key that anybody writes
  Separator: string = #1#1;

function Join(const Prefix, Name: string): string;
begin
  Result := IfThen(Prefix = '', Name, Prefix + Separator + Name);
end;

constructor TTomlLines.Create(const Text: string);
begin
  FText := Text;
  FPosition := 1;
  FLine := 1;
  FLines := TDictionary<string, Integer>.Create;
  FCounts := TDictionary<string, Integer>.Create;
  Scan;
end;

constructor TTomlLines.CreateFrom(const Positions: TArray<string>);
begin
  FLines := TDictionary<string, Integer>.Create;
  FCounts := TDictionary<string, Integer>.Create;
  for var Position in Positions do
  begin
    var Split := Position.IndexOf(' ');
    FLines.AddOrSetValue(Position.Substring(Split + 1), Position.Substring(0, Split).ToInteger);
  end;
end;

function TTomlLines.Export(const Name: string): TArray<string>;
begin
  Result := nil;
  for var Pair in FLines do
    if (Pair.Key = Name) or Pair.Key.StartsWith(Name + Separator) then
      Result := Result + [Pair.Value.ToString + ' ' + Pair.Key];
end;

destructor TTomlLines.Destroy;
begin
  FLines.Free;
  FCounts.Free;
  inherited;
end;

function TTomlLines.Find(const Path: TArray<string>): Integer;
begin
  for var Count := Length(Path) downto 1 do
    if FLines.TryGetValue(string.Join(Separator, Path[0..Count - 1]), Result) then
      Exit;
  Result := 1;
end;

function TTomlLines.Peek(Offset: Integer = 0): Char;
begin
  Result := #0;
  if FPosition + Offset <= Length(FText) then
    Result := FText[FPosition + Offset];
end;

procedure TTomlLines.Advance(Count: Integer = 1);
begin
  for var I := 1 to Count do
  begin
    if Peek = #10 then
      Inc(FLine);
    Inc(FPosition);
  end;
end;

procedure TTomlLines.SkipBlank(NewLines: Boolean);
begin
  while FPosition <= Length(FText) do
    if Peek in [' ', #9, #13] then
      Advance
    else if NewLines and (Peek = #10) then
      Advance
    else if NewLines and (Peek = '#') then
      while not (Peek in [#0, #10]) do
        Advance
    else
      Break;
end;

procedure TTomlLines.SkipText;
begin
  var Quote := Peek;
  var Long := (Peek(1) = Quote) and (Peek(2) = Quote);
  if not Long and (Peek(1) = Quote) then
  begin
    Advance(2);
    Exit;
  end;
  Advance(IfThen(Long, 3, 1));
  while FPosition <= Length(FText) do
    if (Quote = '"') and (Peek = '\') then
      Advance(2)
    else if Peek <> Quote then
      Advance
    else if not Long then
    begin
      Advance;
      Exit;
    end
    else if (Peek(1) = Quote) and (Peek(2) = Quote) then
    begin
      Advance(3);
      // Up to two quotes may stand before the closing ones
      while Peek = Quote do
        Advance;
      Exit;
    end
    else
      Advance;
end;

function TTomlLines.ReadKey(const Prefix: string): string;
begin
  Result := Prefix;
  while True do
  begin
    SkipBlank(False);
    var Start := FPosition;
    var Name := '';
    if Peek in ['"', ''''] then
    begin
      SkipText;
      Name := FText[Start + 1..FPosition - 2];
    end
    else
    begin
      while Peek in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] do
        Advance;
      Name := FText[Start..FPosition - 1];
    end;
    Result := Join(Result, Name);
    SkipBlank(False);
    if Peek <> '.' then
      Break;
    // The tables on the way to a dotted key
    if not FLines.ContainsKey(Result) then
      FLines.Add(Result, FLine);
    Advance;
  end;
end;

procedure TTomlLines.Note(const Path: string; Line: Integer);
begin
  FLines.AddOrSetValue(Path, Line);
end;

procedure TTomlLines.ReadPair(const Prefix: string);
begin
  var Line := FLine;
  var Path := ReadKey(Prefix);
  Note(Path, Line);
  SkipBlank(False);
  // The `=`
  Advance;
  ReadValue(Path);
end;

procedure TTomlLines.ReadValue(const Path: string);
begin
  SkipBlank(True);
  case Peek of
    '"', '''': SkipText;
    '[':
    begin
      Advance;
      var Index := 0;
      while True do
      begin
        SkipBlank(True);
        if Peek in [']', #0] then
          Break;
        Note(Join(Path, Index.ToString), FLine);
        ReadValue(Join(Path, Index.ToString));
        Inc(Index);
        SkipBlank(True);
        if Peek = ',' then
          Advance;
      end;
      Advance;
    end;
    '{':
    begin
      Advance;
      while True do
      begin
        SkipBlank(True);
        if Peek in ['}', #0] then
          Break;
        ReadPair(Path);
        SkipBlank(True);
        if Peek = ',' then
          Advance;
      end;
      Advance;
    end;
  else
    while not (Peek in [#0, #10, ',', ']', '}', '#']) do
      Advance;
  end;
end;

procedure TTomlLines.ReadHeader(out Path: string);
begin
  var Line := FLine;
  var IsItem := Peek(1) = '[';
  Advance(IfThen(IsItem, 2, 1));
  // A table below an array of tables belongs to its last item
  Path := '';
  while True do
  begin
    SkipBlank(False);
    var Start := FPosition;
    if Peek in ['"', ''''] then
    begin
      SkipText;
      Path := Join(Path, FText[Start + 1..FPosition - 2]);
    end
    else
    begin
      while Peek in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-'] do
        Advance;
      Path := Join(Path, FText[Start..FPosition - 1]);
    end;
    SkipBlank(False);
    if Peek <> '.' then
      Break;
    Advance;
    var Count := 0;
    if FCounts.TryGetValue(Path, Count) then
      Path := Join(Path, (Count - 1).ToString)
    else if not FLines.ContainsKey(Path) then
      Note(Path, Line);
  end;
  Advance(IfThen(IsItem, 2, 1));
  if IsItem then
  begin
    var Count := 0;
    if not FCounts.TryGetValue(Path, Count) then
      Note(Path, Line);
    FCounts.AddOrSetValue(Path, Count + 1);
    Path := Join(Path, Count.ToString);
  end;
  Note(Path, Line);
end;

procedure TTomlLines.Scan;
begin
  var Table := '';
  while True do
  begin
    SkipBlank(True);
    case Peek of
      #0: Break;
      '[': ReadHeader(Table);
    else
      ReadPair(Table);
    end;
  end;
end;

end.
