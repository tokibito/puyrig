// The end of puyrig on the target, which the bootstrap script of Puyrig.Remote starts
unit Puyrig.Agent;

interface

function RunAgent: Integer;

implementation

uses
  Puy.Console,
  Puy.Crypto,
  Puy.Paths,
  Puy.Tar,
  Puy.Tasks,
  Puyrig.Common,
  Puyrig.Fields,
  Puyrig.Host,
  Puyrig.Platform,
  Puyrig.Project,
  Puyrig.Runner,
  Puyrig.State,
  Puyrig.Steps,
  Puyrig.Wire,
  System.Classes,
  System.IOUtils,
  System.JSON,
  System.SysUtils,
  System.ZLib;

const
  // For what a puyrig that was killed has left. A shorter time could be one that still runs
  OldAfterHours = 24;

// A connection that is gone must not keep the present step from coming to its end
procedure Say(const Name: string; const Value: TJSONValue);
begin
  var Line := TJSONObject.Create;
  Line.AddPair(Name, Value);
  try
    WriteLn(Mark, Line.ToJSON);
    Flush(Output);
  except
    on E: EInOutError do
      Exit;
  end;
end;

procedure DeleteOld(const Parent: string);
begin
  for var Path in TDirectory.GetDirectories(Parent) do
    if TInstant.Now.ToUnixSeconds - TFile.GetInfo(Path).Modified div 1000000000 >
        OldAfterHours * 3600 then
      TDirectory.Delete(Path, True);
end;

procedure Receive(const Wire: TWire; Size: Int64; const Directory: string);
begin
  var Archive := TPath.Combine(Directory, 'files.tar.gz');
  var Stream := TFile.CreateNew(
    Archive,
    [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerWrite]
  );
  Wire.ReadBlock(
    Size,
    procedure(Part: TBytes)
    begin
      Stream.WriteBuffer(Part, Length(Part));
    end
  );
  Stream.Close;
  if Size > 0 then
    TTarReader.Create(TZDecompressionStream.Create(TFile.OpenRead(Archive), 31))
        .ExtractAll(TPath.Combine(Directory, 'project'));
  TFile.Delete(Archive);
end;

procedure Work(const Wire: TWire; const Order: TJSONObject; const Platform: IPlatform);
begin
  var Mode := TMode.Plan;
  if Order.GetValue<string>('mode') = 'apply' then
    Mode := TMode.Apply;
  var Lock: TFileLock := nil;
  if (Mode = TMode.Apply) and not TFileLock.TryAcquire(Platform.LockPath, Lock) then
    raise EPuyrig.Create('another puyrig is setting up this computer; try again when it is done');

  var OwnerOnly: TFilePermissions := [
    TFilePermission.fpOwnerRead,
    TFilePermission.fpOwnerWrite,
    TFilePermission.fpOwnerExecute
  ];
  var Parent := TPath.Combine(Platform.StateDirectory, 'work');
  TDirectory.CreateDirectory(Parent);
  TFile.SetPermissions(Parent, OwnerOnly);
  DeleteOld(Parent);
  var Directory := TPath.Combine(Parent, TCryptoRandom.Token(8));
  TDirectory.CreateNew(Directory, OwnerOnly);
  try
    TDirectory.CreateDirectory(TPath.Combine(Directory, 'project'));
    var Text: TBytes := nil;
    Wire.ReadBlock(
      Order.GetValue<Int64>('project'),
      procedure(Part: TBytes)
      begin
        Text := Text + Part;
      end
    );
    Receive(Wire, Order.GetValue<Int64>('files'), Directory);

    var Roles: TArray<string>;
    var Project := TProject.Unpack(
      TEncoding.UTF8.GetString(Text),
      TPath.Combine(Directory, 'project'),
      Roles
    );
    var Target := TTarget.Create;
    Target.Platform := Platform;
    Target.ProjectDirectory := Project.Directory;
    Target.Secrets := Project.Secrets;
    Target.State := TState.Create(TPath.Combine(Platform.StateDirectory, 'state.json'));
    var Problems := TProblems.Create;
    var Steps := Project.StepsFor(Roles, nil, Target, Problems);
    // The other end has checked the same steps with the same facts
    if Length(Problems.Texts) > 0 then
      raise EPuyrig.Create(string.Join(#10, Problems.Texts));

    // Nothing more comes. The end means that the connection is gone
    var Watching := TTask.Detached(
      procedure
      begin
        try
          Wire.ReadBlock(
            High(Int64),
            procedure(Part: TBytes)
            begin
            end
          );
        except
          on E: ECanceledError do
            Exit;
          on E: Exception do
            Target.IsAlone := True;
        end;
      end
    );
    var Summary := RunSteps(
      Steps,
      Target,
      Mode,
      procedure(Report: TReport)
      begin
        Say('report', ReportToJson(Report));
      end
    );
    Watching.Cancel;
    Say('summary', SummaryToJson(Summary));
  finally
    TDirectory.Delete(Directory, True);
    if Lock <> nil then
      Lock.Release;
  end;
end;

function RunAgent: Integer;
begin
  Result := 0;
  var Wire := TWire.Create(
    function(var Buffer: TBytes): Integer
    begin
      Result := TConsole.Input.Read(Buffer, Length(Buffer));
    end
  );
  try
    // Also tells that sudo has let it through
    Say('hello', TJSONString.Create(AppVersion));
    // The name comes from the project
    var Line: string;
    if not Wire.ReadLine(Line) then
      Exit;
    var Platform := LocalPlatform(Line);
    Say('facts', FactsToJson(Platform.Facts));
    // Without an order there was something wrong with the steps for these facts
    if not Wire.ReadLine(Line) then
      Exit;
    Work(Wire, TJSONObject.ParseJSONValue(Line) as TJSONObject, Platform);
  except
    on E: Exception do
    begin
      if E is ECanceledError then
        raise;
      Say('error', TJSONString.Create(PlainText(E.Message)));
    end;
  end;
end;

end.
