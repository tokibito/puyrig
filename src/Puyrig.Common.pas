// What the other units share: the exception and small helpers
unit Puyrig.Common;

interface

const
  AppVersion = '0.1.0';

type
  // A failure to show to the user as it is, without a stack trace
  EPuyrig = class(Exception);

function OnWindows: Boolean;
function OnMacOS: Boolean;

// Text from a file or another program, without what would control a terminal
function PlainText(const S: string): string;

// The one of Known that Name was probably meant to be, or empty
function Nearest(const Name: string; const Known: TArray<string>): string;

function Contains(const List: TArray<string>; const Value: string): Boolean;

implementation

uses
  System.Math,
  System.RegularExpressions,
  System.SysUtils;

function OnWindows: Boolean;
begin
  Result := TOSVersion.Platform = TOSVersion.TPlatform.pfWindows;
end;

function OnMacOS: Boolean;
begin
  Result := TOSVersion.Platform = TOSVersion.TPlatform.pfMacOS;
end;

function PlainText(const S: string): string;
begin
  // Whole sequences first, so that no `[0m` stays, and then every control character alone
  var Text := TRegEx.Replace(S, '\x1B\[[\x20-\x3F]*[\x40-\x7E]', '');
  Result := TRegEx.Replace(Text, '[\x00-\x08\x0B-\x1F\x7F-\x{9F}]', '');
end;

// How many characters to add, drop, change or swap with the next one to get from A to B
function Distance(const A, B: string): Integer;
begin
  var Table: TArray<TArray<Integer>>;
  SetLength(Table, Length(A) + 1);
  for var I := 0 to Length(A) do
  begin
    SetLength(Table[I], Length(B) + 1);
    Table[I][0] := I;
  end;
  for var J := 0 to Length(B) do
    Table[0][J] := J;
  for var I := 1 to Length(A) do
    for var J := 1 to Length(B) do
    begin
      var Cost := Min(Table[I - 1][J], Table[I][J - 1]) + 1;
      Cost := Min(Cost, Table[I - 1][J - 1] + Ord(A[I] <> B[J]));
      if (I > 1) and (J > 1) and (A[I] = B[J - 1]) and (A[I - 1] = B[J]) then
        Cost := Min(Cost, Table[I - 2][J - 2] + 1);
      Table[I][J] := Cost;
    end;
  Result := Table[Length(A)][Length(B)];
end;

function Nearest(const Name: string; const Known: TArray<string>): string;
begin
  Result := '';
  // More than a third of the letters wrong is another word
  var Best := Min(2, Length(Name) div 3) + 1;
  for var Candidate in Known do
  begin
    var Steps := Distance(Name.ToLower, Candidate);
    if Steps < Best then
    begin
      Best := Steps;
      Result := Candidate;
    end;
  end;
end;

function Contains(const List: TArray<string>; const Value: string): Boolean;
begin
  for var Item in List do
    if Item = Value then
      Exit(True);
  Result := False;
end;

end.
