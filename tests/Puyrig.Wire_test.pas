unit Puyrig.Wire_test;

interface

implementation

uses
  Puy.Testing,
  Puyrig.Common,
  Puyrig.Runner,
  Puyrig.Wire,
  System.JSON,
  System.SysUtils;

// Gives the parts one after the other
function WireOf(const Parts: TArray<string>): TWire;
begin
  var Next := 0;
  Result := TWire.Create(
    function(var Buffer: TBytes): Integer
    begin
      if Next > High(Parts) then
        Exit(0);
      var Data := TEncoding.UTF8.GetBytes(Parts[Next]);
      Inc(Next);
      for var I := 0 to High(Data) do
        Buffer[I] := Data[I];
      Result := Length(Data);
    end
  );
end;

[Test]
procedure ReadsLinesAndBlocks;
begin
  var Wire := WireOf(['one'#13#10'tw', 'o'#10'12', '345three'#10, 'end']);
  var Line: string;
  Assert(Wire.ReadLine(Line) and (Line = 'one'));
  Assert(Wire.ReadLine(Line) and (Line = 'two'));
  var Block := '';
  Wire.ReadBlock(
    5,
    procedure(Part: TBytes)
    begin
      Block := Block + TEncoding.UTF8.GetString(Part);
    end
  );
  Assert(Block = '12345');
  Assert(Wire.ReadLine(Line) and (Line = 'three'));
  Assert(Wire.ReadLine(Line) and (Line = 'end'));
  Assert(not Wire.ReadLine(Line));
  AssertRaises<EPuyrig>(
    procedure
    begin
      Wire.ReadBlock(
        1,
        procedure(Part: TBytes)
        begin
        end
      );
    end
  );
end;

[Test]
procedure SeesPromptsWithoutAnEndOfLine;
begin
  var Line: string;
  // sudo, and sudo-rs, whose own words may come later
  var Wire := WireOf(['note'#10'pass', 'word:', 'next'#10]);
  Assert(Wire.ReadLine(Line, 'password:') and (Line = 'note'));
  Assert(Wire.ReadLine(Line, 'password:') and (Line = 'password:'));
  Assert(Wire.ReadLine(Line, 'password:') and (Line = 'next'));
  Wire := WireOf(['[sudo: password:] Pass', 'word: '#10, 'x']);
  Assert(Wire.ReadLine(Line, 'password:') and Line.StartsWith('[sudo: password:]'));
end;

[Test]
procedure SendsReports;
begin
  var Report := Default(TReport);
  Report.State := 'changed';
  Report.Title := 'file /ä "x"';
  Report.Place := 'a.toml:3';
  Report.Details := ['one'#10'two', 'three'];
  var Back := ReportFromJson(
    TJSONObject.ParseJSONValue(ReportToJson(Report).ToJSON) as TJSONObject
  );
  Assert(Back.Text = Report.Text);
  var Summary := Default(TSummary);
  Summary.Count := 5;
  Summary.Changed := 2;
  Summary.Failed := True;
  Assert(
    SummaryFromJson(TJSONObject.ParseJSONValue(SummaryToJson(Summary).ToJSON) as TJSONObject)
        .Text(TMode.Apply) = Summary.Text(TMode.Apply)
  );
end;

end.
