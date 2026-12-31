// The difference between two texts, line by line
unit Puyrig.Diff;

interface

// With `-` and `+` in front of what goes and what comes, and up to three lines around them. Empty if
// they are the same. Only the numbers of lines for long texts
function DiffText(const Before, After: string): string;

implementation

uses
  System.Math,
  System.SysUtils;

const
  Around = 3;
  // Of the part that differs. The time and the memory grow with the square
  MostLines = 1000;

function SplitLines(const Text: string): TArray<string>;
begin
  if Text = '' then
    Exit(nil);
  Result := Text.Split([#10]);
  if Result[High(Result)] = '' then
    SetLength(Result, Length(Result) - 1)
  else
    Result[High(Result)] := Result[High(Result)] + ' (no end of line)';
end;

function DiffText(const Before, After: string): string;
begin
  Result := '';
  if Before = After then
    Exit;
  var Old := SplitLines(Before);
  var New := SplitLines(After);
  var First := 0;
  while (First < Min(Length(Old), Length(New))) and (Old[First] = New[First]) do
    Inc(First);
  var Tail := 0;
  while (Tail < Min(Length(Old), Length(New)) - First) and
      (Old[High(Old) - Tail] = New[High(New) - Tail]) do
    Inc(Tail);
  var Rows := Length(Old) - First - Tail;
  var Columns := Length(New) - First - Tail;
  if (Rows > MostLines) or (Columns > MostLines) then
    Exit(Format('(%d lines become %d)', [Length(Old), Length(New)]));

  // Common[I][J]: how many lines the parts from I and from J on have in common
  var Common: TArray<TArray<Integer>>;
  SetLength(Common, Rows + 1);
  for var I := 0 to Rows do
    SetLength(Common[I], Columns + 1);
  for var I := Rows - 1 downto 0 do
    for var J := Columns - 1 downto 0 do
      if Old[First + I] = New[First + J] then
        Common[I][J] := Common[I + 1][J + 1] + 1
      else
        Common[I][J] := Max(Common[I + 1][J], Common[I][J + 1]);

  var Lines: TArray<string> := nil;
  for var I := 0 to First - 1 do
    Lines := Lines + ['  ' + Old[I]];
  var Row := 0;
  var Column := 0;
  while (Row < Rows) or (Column < Columns) do
    if (Row < Rows) and (Column < Columns) and (Old[First + Row] = New[First + Column]) then
    begin
      Lines := Lines + ['  ' + Old[First + Row]];
      Inc(Row);
      Inc(Column);
    end
    else if (Column = Columns) or
        ((Row < Rows) and (Common[Row + 1][Column] >= Common[Row][Column + 1])) then
    begin
      Lines := Lines + ['- ' + Old[First + Row]];
      Inc(Row);
    end
    else
    begin
      Lines := Lines + ['+ ' + New[First + Column]];
      Inc(Column);
    end;
  for var I := Length(Old) - Tail to High(Old) do
    Lines := Lines + ['  ' + Old[I]];

  var Shown: TArray<string> := nil;
  var LastShown := -1;
  for var I := 0 to High(Lines) do
  begin
    var IsNear := False;
    for var J := Max(0, I - Around) to Min(High(Lines), I + Around) do
      if not Lines[J].StartsWith('  ') then
        IsNear := True;
    if not IsNear then
      Continue;
    if I > LastShown + 1 then
      Shown := Shown + ['...'];
    Shown := Shown + [Lines[I]];
    LastShown := I;
  end;
  Result := string.Join(#10, Shown);
end;

end.
