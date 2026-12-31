// What puyrig remembers on the target, because it cannot be seen there: which files a service has read,
// and which archive a file is from. Without it, a service starts again and an archive is unpacked once
// more than needed
unit Puyrig.State;

interface

uses
  System.JSON;

type
  TState = class(TRefObject)
  private
    FPath: string;
    FValues: TJSONObject;
    procedure Load;
  public
    // The file at Path comes with the first value
    constructor Create(const Path: string);
    // Empty for one that is not there
    function Get(const Key: string): string;
    function Keys: TArray<string>;
    // Writes the file at once, so that a later failure takes nothing away
    procedure Put(const Key, Value: string);
  end;

implementation

uses
  Puy.Crypto,
  Puyrig.Common,
  System.IOUtils,
  System.SysUtils;

constructor TState.Create(const Path: string);
begin
  FPath := Path;
end;

procedure TState.Load;
begin
  if FValues <> nil then
    Exit;
  FValues := TJSONObject.Create;
  if not TFile.Exists(FPath) then
    Exit;
  var Value := TJSONObject.ParseJSONValue(TFile.ReadAllText(FPath));
  // One that is damaged counts as empty
  if Value is TJSONObject then
    FValues := TJSONObject(Value);
end;

function TState.Get(const Key: string): string;
begin
  Load;
  Result := '';
  var Value := FValues.GetValue(Key);
  if Value is TJSONString then
    Result := Value.Value;
end;

function TState.Keys: TArray<string>;
begin
  Load;
  Result := nil;
  for var Pair in FValues do
    Result := Result + [Pair.JsonString.Value];
end;

procedure TState.Put(const Key, Value: string);
begin
  Load;
  FValues.RemovePair(Key);
  FValues.AddPair(Key, Value);
  TDirectory.CreateDirectory(TPath.GetDirectoryName(FPath));
  var Temporary := FPath + '.' + TCryptoRandom.Token(8);
  var Stream := TFile.CreateNew(
    Temporary,
    [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerWrite]
  );
  Stream.WriteText(FValues.Format(2) + #10);
  Stream.Close;
  if not RenameFile(Temporary, FPath) then
    raise EPuyrig.Create('cannot write `' + FPath + '`');
end;

end.
