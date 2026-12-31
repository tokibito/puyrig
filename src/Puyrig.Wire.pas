// How puyrig and the puyrig on a target talk: lines, and blocks of known length in between
unit Puyrig.Wire;

interface

uses
  Puyrig.Platform,
  Puyrig.Runner,
  System.JSON,
  System.SysUtils;

const
  // In front of each line from the target that is meant for puyrig. Others are what programs say
  Mark = 'puyrig> ';

type
  TReadBytes = reference to function(var Buffer: TBytes): Integer;

  TWire = class(TRefObject)
  private
    FRead: TReadBytes;
    FWaiting: TBytes;
    FIsAtEnd: Boolean;
    function Fill: Boolean;
  public
    constructor Create(const Read: TReadBytes);
    // Without its end. False when there is no more. A line is also complete with Prompt at its end, which
    // sudo writes without one
    function ReadLine(out Line: string; const Prompt: string = ''): Boolean;
    // Gives exactly Count bytes to Take, in parts
    procedure ReadBlock(Count: Int64; const Take: TProc<TBytes>);
  end;

function FactsToJson(const Facts: TFacts): TJSONObject;
function FactsFromJson(const Value: TJSONObject): TFacts;
function ReportToJson(const Report: TReport): TJSONObject;
function ReportFromJson(const Value: TJSONObject): TReport;
function SummaryToJson(const Summary: TSummary): TJSONObject;
function SummaryFromJson(const Value: TJSONObject): TSummary;

implementation

uses
  Puyrig.Common;

const
  // Of a line. More is nothing that puyrig has sent
  Longest = 64 * 1024 * 1024;

constructor TWire.Create(const Read: TReadBytes);
begin
  FRead := Read;
end;

function TWire.Fill: Boolean;
begin
  var Buffer: TBytes;
  SetLength(Buffer, 65536);
  var Count := 0;
  if not FIsAtEnd then
    Count := FRead(Buffer);
  FIsAtEnd := Count = 0;
  if Count > 0 then
    FWaiting := FWaiting + Buffer[0..Count - 1];
  Result := Count > 0;
end;

function TWire.ReadLine(out Line: string; const Prompt: string = ''): Boolean;
begin
  var Searched := 0;
  while True do
  begin
    for var I := Searched to High(FWaiting) do
      if FWaiting[I] = 10 then
      begin
        Line := TEncoding.UTF8.GetString(FWaiting[0..I - 1]).TrimRight([#13]);
        FWaiting := FWaiting[I + 1..];
        Exit(True);
      end;
    Searched := Length(FWaiting);
    if (Prompt <> '') and (Searched < 4096) then
    begin
      Line := TEncoding.UTF8.GetString(FWaiting);
      if Line.Contains(Prompt) then
      begin
        FWaiting := nil;
        Exit(True);
      end;
    end;
    if (Searched > Longest) or not Fill then
      Break;
  end;
  Line := TEncoding.UTF8.GetString(FWaiting);
  FWaiting := nil;
  Result := Line <> '';
end;

procedure TWire.ReadBlock(Count: Int64; const Take: TProc<TBytes>);
begin
  while Count > 0 do
  begin
    if (Length(FWaiting) = 0) and not Fill then
      raise EPuyrig.Create('the connection ended too early');
    if Length(FWaiting) <= Count then
    begin
      Dec(Count, Length(FWaiting));
      Take(FWaiting);
      FWaiting := nil;
    end
    else
    begin
      var Size := Integer(Count);
      Take(FWaiting[0..Size - 1]);
      FWaiting := FWaiting[Size..];
      Count := 0;
    end;
  end;
end;

function FactsToJson(const Facts: TFacts): TJSONObject;
begin
  Result := TJSONObject.Create;
  for var Name in FactNames do
    Result.AddPair(Name, FactOf(Facts, Name));
end;

function FactsFromJson(const Value: TJSONObject): TFacts;
begin
  Result := Default(TFacts);
  Result.Os := Value.GetValue<string>('os');
  Result.Family := Value.GetValue<string>('family');
  Result.Distro := Value.GetValue<string>('distro');
  Result.Version := Value.GetValue<string>('distro_version');
  Result.Codename := Value.GetValue<string>('codename');
  Result.Arch := Value.GetValue<string>('arch');
  Result.Host := Value.GetValue<string>('host');
  Result.Known := True;
end;

function ReportToJson(const Report: TReport): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.AddPair('state', Report.State);
  Result.AddPair('title', Report.Title);
  Result.AddPair('place', Report.Place);
  var Details := TJSONArray.Create;
  for var Detail in Report.Details do
    Details.Add(Detail);
  Result.AddPair('details', Details);
end;

function ReportFromJson(const Value: TJSONObject): TReport;
begin
  Result := Default(TReport);
  Result.State := PlainText(Value.GetValue<string>('state'));
  Result.Title := PlainText(Value.GetValue<string>('title'));
  Result.Place := PlainText(Value.GetValue<string>('place'));
  for var Detail in Value.GetValue('details') as TJSONArray do
    Result.Details := Result.Details + [PlainText(Detail.Value)];
end;

function SummaryToJson(const Summary: TSummary): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.AddPair('count', Summary.Count);
  Result.AddPair('unchanged', Summary.Unchanged);
  Result.AddPair('changed', Summary.Changed);
  Result.AddPair('open', Summary.Open);
  Result.AddPair('undone', Summary.Undone);
  Result.AddPair('failed', Summary.Failed);
end;

function SummaryFromJson(const Value: TJSONObject): TSummary;
begin
  Result := Default(TSummary);
  Result.Count := Value.GetValue<Integer>('count');
  Result.Unchanged := Value.GetValue<Integer>('unchanged');
  Result.Changed := Value.GetValue<Integer>('changed');
  Result.Open := Value.GetValue<Integer>('open');
  Result.Undone := Value.GetValue<Integer>('undone');
  Result.Failed := Value.GetValue<Boolean>('failed');
end;

end.
