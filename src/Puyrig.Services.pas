// Units of systemd: the step `service`
unit Puyrig.Services;

interface

uses
  Puyrig.Fields,
  Puyrig.Steps,
  System.SysUtils;

type
  // What the configuration says about something that is on or off
  TWish = (Leave, On, Off);

  TServiceStep = class(TStep)
  private
    FUnit: string;
    FIsAbsent: Boolean;
    FHasFile: Boolean;
    FFile: TBytes;
    FHasOverride: Boolean;
    FOverride: TBytes;
    FEnabled: TWish;
    FRunning: TWish;
    FMasked: TWish;
    FRestartOn: TArray<string>;
    FReloadOn: TArray<string>;
    function FilePath: string;
    function OverridePath: string;
    function Watched(IsReload: Boolean): TArray<string>;
    function Changed(IsReload: Boolean; const Target: TTarget): string;
    procedure Remember(IsReload: Boolean; const Target: TTarget);
    procedure WriteFiles(const Target: TTarget);
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  // Start, stop, restart or reload in a task
  TActionStep = class(TStep)
  private
    FAction: string;
    FUnit: string;
  public
    constructor Create(const Action: string);
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
  end;

implementation

uses
  Puyrig.Commands,
  Puyrig.Common,
  Puyrig.Download,
  Puyrig.Files,
  System.IOUtils,
  System.RegularExpressions;

const
  UnitDirectory = '/etc/systemd/system/';
  // A program that cannot work often ends only after a moment
  Settling = 2000;
  // For those that tell when they are ready
  LongestStart = 90000;

type
  TUnitState = record
    // loaded, not-found, masked ...
    Load: string;
    // active, inactive, failed, activating ...
    Active: string;
    NeedsReload: Boolean;
    // How often systemd has started it again
    Restarts: string;
    // enabled, disabled, static ...
    Enabled: string;
  end;

procedure RequireSystemd;
begin
  if not TDirectory.Exists('/run/systemd/system') then
    raise EPuyrig.Create(
      'systemd does not run on this computer, so there are no services to set up'
    );
end;

function StateOf(const Name: string): TUnitState;
begin
  RequireSystemd;
  Result := Default(TUnitState);
  for var Line in Ask(
    'systemctl',
    ['show', Name, '-p', 'LoadState,ActiveState,NeedDaemonReload,NRestarts,UnitFileState']
  )
      .Split([#10]) do
  begin
    var Split := Line.IndexOf('=');
    if Split < 0 then
      Continue;
    var Value := Line.Substring(Split + 1);
    case Line.Substring(0, Split) of
      'LoadState': Result.Load := Value;
      'ActiveState': Result.Active := Value;
      'NeedDaemonReload': Result.NeedsReload := Value = 'yes';
      'NRestarts': Result.Restarts := Value;
      'UnitFileState': Result.Enabled := Value;
    end;
  end;
end;

function ReadWish(const Fields: TFields; const Key: string): TWish;
begin
  Result := TWish.Leave;
  if Fields.Has(Key) then
    if Fields.Flag(Key) then
      Result := TWish.On
    else
      Result := TWish.Off;
end;

function ReadUnit(const Fields: TFields; const Key: string; const Target: TTarget): TBytes;
begin
  Result := nil;
  var Name := ProjectFile(Fields, Key, Target);
  if Name = '' then
    Exit;
  Result := TFile.ReadAllBytes(Target.FileOf(Name));
  if Fields.Flag('template') then
    Result := ExpandFile(Fields, Name, Result);
end;

function ReadPaths(const Fields: TFields; const Key: string): TArray<string>;
begin
  Result := Fields.Texts(Key);
  for var Path in Result do
    if (Path <> '') and not Path.StartsWith('/') and not Fields.IsOpen(Key) then
      Fields.Wrong(Key, 'write whole paths, from `/`');
end;

function ReadUnitName(const Fields: TFields; const Key: string): string;
begin
  Result := Fields.Needed(Key);
  if (Result <> '') and not Fields.IsOpen(Key) and
      not TRegEx.IsMatch(Result, '^[A-Za-z0-9_][A-Za-z0-9:_.@\\-]*$') then
    Fields.Wrong(Key, '`' + Result + '` is not the name of a unit');
  if not TRegEx.IsMatch(
    Result,
    '\.(service|socket|timer|mount|automount|path|target|slice|swap)$'
  ) then
    Result := Result + '.service';
end;

procedure TServiceStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FUnit := ReadUnitName(Fields, 'service');
  Title := 'service ' + FUnit;
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
  begin
    RefuseKeys(
      Fields,
      [
        'unit',
        'override',
        'template',
        'enabled',
        'running',
        'masked',
        'restart_on',
        'reload_on'
      ],
      'not together with state = "absent"'
    );
    Exit;
  end;
  FHasFile := Fields.Has('unit');
  if FHasFile then
    FFile := ReadUnit(Fields, 'unit', Target);
  FHasOverride := Fields.Has('override');
  if FHasOverride then
    FOverride := ReadUnit(Fields, 'override', Target);
  if Fields.Has('template') and not FHasFile and not FHasOverride then
    Fields.Wrong('template', 'only for `unit` and `override`');
  FEnabled := ReadWish(Fields, 'enabled');
  FRunning := ReadWish(Fields, 'running');
  FMasked := ReadWish(Fields, 'masked');
  if (FMasked = TWish.On) and
      (FHasFile or (FEnabled = TWish.On) or (FRunning = TWish.On)) then
    Fields.Wrong(
      'masked',
      'a masked unit has no file of its own, and cannot be enabled or running'
    );
  FRestartOn := ReadPaths(Fields, 'restart_on');
  FReloadOn := ReadPaths(Fields, 'reload_on');
  if not FHasFile and not FHasOverride and (FEnabled = TWish.Leave) and
      (FRunning = TWish.Leave) and
      (FMasked = TWish.Leave) and
      (Length(FRestartOn) + Length(FReloadOn) = 0) then
    Fields.Wrong('', 'say what the service should be, such as running = true and enabled = true');
end;

function TServiceStep.Claim: string;
begin
  Result := 'service ' + FUnit;
end;

function TServiceStep.FilePath: string;
begin
  Result := UnitDirectory + FUnit;
end;

function TServiceStep.OverridePath: string;
begin
  Result := UnitDirectory + FUnit + '.d/puyrig.conf';
end;

function TServiceStep.Watched(IsReload: Boolean): TArray<string>;
begin
  if IsReload then
    Exit(FReloadOn);
  Result := FRestartOn;
  if FHasFile then
    Result := Result + [FilePath];
  if FHasOverride then
    Result := Result + [OverridePath];
end;

function StateKey(IsReload: Boolean; const Name, Path: string): string;
begin
  Result := IfThen(IsReload, 'reload ', 'restart ') + Name + ' ' + Path;
end;

// Why the service has to read its files again, or empty. What counts is what they were like when it last
// did, and not whether puyrig has just written them: it may have been cut short in between, and others
// change files, too
function TServiceStep.Changed(IsReload: Boolean; const Target: TTarget): string;
begin
  Result := '';
  var Paths: TArray<string> := nil;
  var IsKnown := True;
  for var Path in Watched(IsReload) do
  begin
    if not TFile.Exists(Path) then
      raise EPuyrig.Create('there is no file `' + Path + '`, on which the service depends');
    var Known := Target.State.Get(StateKey(IsReload, FUnit, Path));
    if Known = '' then
      IsKnown := False;
    if Known <> HashOfFile(Path) then
      Paths := Paths + [Path];
  end;
  if Length(Paths) = 0 then
    Exit;
  if IsKnown then
    Result := string.Join(', ', Paths) + ' changed'
  else
    Result := 'it is not known whether it has read ' + string.Join(', ', Paths);
end;

procedure TServiceStep.Remember(IsReload: Boolean; const Target: TTarget);
begin
  for var Path in Watched(IsReload) do
    if TFile.Exists(Path) then
      Target.State.Put(StateKey(IsReload, FUnit, Path), HashOfFile(Path));
end;

function PlainAccess: TAccess;
begin
  Result := Default(TAccess);
  Result.HasMode := True;
  Result.Mode := PlainFile;
end;

procedure AddFile(
  const Path: string;
  const Content: TBytes;
  const Target: TTarget;
  var Difference: TDifference
);
begin
  var Own := Default(TDifference);
  CompareFile(Path, Content, PlainAccess, Target, Own);
  for var Change in Own.Changes do
    AddChange(Difference, Path + ': ' + Change);
  if Own.Diff <> '' then
    Difference.Diff := Difference.Diff + IfThen(Difference.Diff <> '', #10) + Own.Diff;
end;

function IsEnabled(const State: TUnitState): Boolean;
begin
  Result := Contains(
    ['enabled', 'enabled-runtime', 'alias', 'indirect', 'generated'],
    State.Enabled
  );
end;

function TServiceStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  var State := StateOf(FUnit);
  if FIsAbsent then
  begin
    if (State.Active = 'active') and (State.Load <> 'not-found') and not IsFileAt(FilePath) then
      raise EPuyrig.Create(
        FUnit + ' belongs to a package; remove that, or use running = false and enabled = false'
      );
    if IsFileAt(FilePath) then
      AddChange(Result, 'stop it, and remove ' + FilePath);
    if IsFileAt(OverridePath) then
      AddChange(Result, 'remove ' + OverridePath);
    Exit;
  end;
  if FHasFile then
    AddFile(FilePath, FFile, Target, Result);
  if FHasOverride then
    AddFile(OverridePath, FOverride, Target, Result);
  if (State.Load = 'not-found') and not FHasFile then
    raise EPuyrig.Create(
      'there is no unit ' + FUnit + '; install its package first, or give its file with `unit`'
    );
  var HasNewFiles := Length(Result.Changes) > 0;
  if State.NeedsReload and not HasNewFiles then
    AddChange(Result, 'make systemd read its files again');

  if (FMasked = TWish.On) and (State.Load <> 'masked') then
    AddChange(Result, 'mask it')
  else if (FMasked = TWish.Off) and (State.Load = 'masked') then
    AddChange(Result, 'unmask it')
  else if (State.Load = 'masked') and ((FRunning = TWish.On) or (FEnabled = TWish.On)) then
    raise EPuyrig.Create(FUnit + ' is masked; add masked = false to change that');

  if (FEnabled = TWish.On) and not IsEnabled(State) then
  begin
    if (State.Enabled = 'static') and not HasNewFiles then
      raise EPuyrig.Create(
        FUnit + ' has no [Install] section, so it cannot be enabled; other units start it'
      );
    AddChange(Result, 'enable it');
  end
  else if (FEnabled = TWish.Off) and IsEnabled(State) then
    AddChange(Result, 'disable it');

  var IsActive := Contains(['active', 'reloading'], State.Active);
  if (FRunning = TWish.On) and not IsActive then
    AddChange(Result, 'start it (it is ' + State.Active + ')')
  else if (FRunning = TWish.Off) and (IsActive or (State.Active = 'activating')) then
    AddChange(Result, 'stop it')
  else if IsActive then
    if HasNewFiles then
      AddChange(Result, 'restart it')
    else
    begin
      var Reason := Changed(False, Target);
      if Reason <> '' then
        AddChange(Result, 'restart it, as ' + Reason)
      else
      begin
        Reason := Changed(True, Target);
        if Reason <> '' then
          AddChange(Result, 'reload it, as ' + Reason);
      end;
    end;
end;

procedure TServiceStep.WriteFiles(const Target: TTarget);
begin
  // Only what differs, so that systemd does not find new files each time
  if FHasFile then
  begin
    var Difference := Default(TDifference);
    CompareFile(FilePath, FFile, PlainAccess, Target, Difference);
    if Length(Difference.Changes) > 0 then
    begin
      // With its real name, which systemd takes for a part of it. Nothing is there yet that could fail
      var Trial := TemporaryNextTo('/run/x');
      TDirectory.CreateNew(Trial, PlainFile + Executable);
      try
        TFile.WriteAllBytes(TPath.Combine(Trial, FUnit), FFile);
        Tell('systemd-analyze', ['verify', '--man=no', TPath.Combine(Trial, FUnit)]);
      finally
        TDirectory.Delete(Trial, True);
      end;
      ReplaceFile(FilePath, FFile, PlainAccess, Target);
    end;
  end;
  if FHasOverride then
  begin
    var Difference := Default(TDifference);
    CompareFile(OverridePath, FOverride, PlainAccess, Target, Difference);
    if Length(Difference.Changes) > 0 then
    begin
      MakeDirectories(TPath.GetDirectoryName(OverridePath));
      ReplaceFile(OverridePath, FOverride, PlainAccess, Target);
    end;
  end;
  // Not only when NeedDaemonReload says so: systemd 252 does not see a new directory for `override`
  if FHasFile or FHasOverride or StateOf(FUnit).NeedsReload then
    Tell('systemctl', ['daemon-reload']);
end;

// `systemctl start` is content with a program that ends at once
procedure WaitUntilItRuns(const Name: string);
begin
  var Start := StateOf(Name);
  var Waited := 0;
  var Steady := 0;
  while (Steady < Settling) and (Waited < LongestStart) do
  begin
    Sleep(250);
    Inc(Waited, 250);
    var State := StateOf(Name);
    if (State.Active = 'failed') or (State.Active = 'inactive') or
        (State.Restarts <> Start.Restarts) then
      Break;
    if State.Active = 'active' then
      Inc(Steady, 250)
    else
      Steady := 0;
  end;
  if Steady >= Settling then
    Exit;
  raise EPuyrig.Create(
    Name + ' was started, but does not keep running. Its journal ends like this:'#10 +
        LastLines(
          PlainText(TryAsk('journalctl', ['-u', Name, '-n', '20', '--no-pager', '-o', 'cat']))
        )
  );
end;

procedure Control(const Action, Name: string);
begin
  // systemd refuses one that has started too often in a short time, even if its file is right by now
  TryAsk('systemctl', ['reset-failed', Name]);
  try
    Tell('systemctl', [Action, Name]);
  except
    on E: EPuyrig do
      raise EPuyrig.Create(
        E.Message + #10 +
            LastLines(
              PlainText(TryAsk('journalctl', ['-u', Name, '-n', '20', '--no-pager', '-o', 'cat']))
            )
      );
  end;
end;

procedure TServiceStep.Apply(const Target: TTarget);
begin
  if FIsAbsent then
  begin
    if TFile.Exists(FilePath) then
    begin
      // In this order: systemd forgets what belongs to a unit without its file
      Tell('systemctl', ['disable', '--now', FUnit]);
      TFile.Delete(FilePath);
    end;
    if TFile.Exists(OverridePath) then
      TFile.Delete(OverridePath);
    Tell('systemctl', ['daemon-reload']);
    // So that nobody sees it as failed
    TryAsk('systemctl', ['reset-failed', FUnit]);
    Exit;
  end;
  if (FMasked = TWish.Off) and (StateOf(FUnit).Load = 'masked') then
    Tell('systemctl', ['unmask', FUnit]);
  WriteFiles(Target);
  if FMasked = TWish.On then
  begin
    Tell('systemctl', ['mask', FUnit]);
    if FRunning <> TWish.Off then
      Exit;
  end;
  var State := StateOf(FUnit);
  if (FEnabled = TWish.On) and not IsEnabled(State) then
    Tell('systemctl', ['enable', FUnit])
  else if (FEnabled = TWish.Off) and IsEnabled(State) then
    Tell('systemctl', ['disable', FUnit]);

  var IsActive := Contains(['active', 'reloading'], State.Active);
  if FRunning = TWish.Off then
  begin
    if IsActive or (State.Active = 'activating') then
      Control('stop', FUnit);
    Exit;
  end;
  if not IsActive then
  begin
    if FRunning <> TWish.On then
      Exit;
    Control('start', FUnit);
  end
  else if Changed(False, Target) <> '' then
    Control('restart', FUnit)
  else if Changed(True, Target) <> '' then
  begin
    Control('reload', FUnit);
    WaitUntilItRuns(FUnit);
    Remember(True, Target);
    Exit;
  end
  else
    Exit;
  WaitUntilItRuns(FUnit);
  // It has read all of them
  Remember(False, Target);
  Remember(True, Target);
end;

{ TActionStep }

constructor TActionStep.Create(const Action: string);
begin
  FAction := Action;
end;

procedure TActionStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FUnit := ReadUnitName(Fields, FAction);
  Title := FAction + ' ' + FUnit;
  Always := True;
  if not Fields.Scope.IsTask then
    Fields.Wrong(
      FAction,
      'only in a task; a role says how a service should be: a step with `service`, and `running`, ' +
          '`restart_on` or `reload_on`'
    );
end;

function TActionStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if StateOf(FUnit).Load = 'not-found' then
    raise EPuyrig.Create('there is no unit ' + FUnit);
  AddChange(Result, FAction + ' it');
end;

procedure TActionStep.Apply(const Target: TTarget);
begin
  Control(FAction, FUnit);
  if FAction = 'stop' then
    Exit;
  WaitUntilItRuns(FUnit);
  // It has read its files, so that the next `apply` does not restart it for them once more
  for var IsReload in [False, True] do
  begin
    if (FAction = 'reload') and not IsReload then
      Continue;
    var Start := StateKey(IsReload, FUnit, '');
    for var Key in Target.State.Keys do
      if Key.StartsWith(Start) and TFile.Exists(Key.Substring(Length(Start))) then
        Target.State.Put(Key, HashOfFile(Key.Substring(Length(Start))));
  end;
end;

end.
