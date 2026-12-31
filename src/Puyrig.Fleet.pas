// Several hosts at the same time, and what to show of them
unit Puyrig.Fleet;

interface

uses
  Puyrig.Project,
  Puyrig.Runner,
  Puyrig.Transport;

type
  TFleetOptions = record
    Mode: TMode;
    // How many hosts at the same time
    Parallel: Integer;
    // So many first, and the others only if all of them are all right. 0 for all at once
    First: Integer;
    // No new host after so many failures. 0 for no limit
    MaxFailures: Integer;
    // nil for the roles of the hosts
    Task: TRole;
  end;

  TFleetResult = record
    Done: Integer;
    Failed: Integer;
    Unreachable: Integer;
    NotTried: Integer;
    // Hosts with something to change, or changed
    Changed: Integer;
  end;

function SetUpHosts(
  const Project: TProject;
  const Hosts: TArray<THost>;
  const Transport: ITransport;
  const Options: TFleetOptions
): TFleetResult;

implementation

uses
  Puy.Console,
  Puy.Tasks,
  Puyrig.Common,
  Puyrig.Remote,
  System.Classes,
  System.DateUtils,
  System.Generics.Collections,
  System.IOUtils,
  System.SysUtils;

const
  // Of what a host has to tell, for the summary. All of it is in its log
  LongestTold = 64 * 1024;
  RunsToKeep = 20;
  NamesToShow = 8;

type
  // Hosts of which the same is to be told
  TGroup = record
    Text: string;
    Names: TArray<string>;
    IsBad: Boolean;
  end;

  TFleet = class(TRefObject)
  private
    FErrand: TErrand;
    FOptions: TFleetOptions;
    FHosts: TArray<THost>;
    FResult: TFleetResult;
    FGroups: TArray<TGroup>;
    FLogs: string;
    FRunning: Integer;
    FHasStatus: Boolean;
    procedure ShowStatus;
    procedure HideStatus;
    procedure Tell(const Host: THost; const Text: string; IsBad: Boolean);
    procedure RunOne(const Host: THost);
    procedure RunMany(const Hosts: TArray<THost>);
    procedure ShowGroups;
  end;

function LogsDirectory: string;
begin
  var Base := GetEnvironmentVariable(IfThen(OnWindows, 'LOCALAPPDATA', 'XDG_STATE_HOME'));
  if not TPath.IsPathRooted(Base) then
    Base := TPath.Combine(TPath.GetHomePath, '.local', 'state');
  Result := TPath.Combine(Base, 'puyrig', 'logs');
end;

// A new directory for this run. Those of the oldest runs go
function NewLogs: string;
begin
  var Parent := LogsDirectory;
  TDirectory.CreateDirectory(Parent);
  var Runs := TDirectory.GetDirectories(Parent);
  TArray.Sort<string>(Runs);
  for var I := 0 to Length(Runs) - RunsToKeep do
    TDirectory.Delete(Runs[I], True);
  Result := TPath.Combine(Parent, FormatDateTime('yyyymmdd-hhnnss-zzz', Now));
  TDirectory.CreateDirectory(Result);
end;

// On the terminal only, and gone at the end
procedure TFleet.ShowStatus;
begin
  if not TConsole.IsTerminal(TStandardStream.Error) or (Length(FHosts) = 1) then
    Exit;
  var Finished := FResult.Done + FResult.Failed + FResult.Unreachable;
  Write(
    ErrOutput,
    Format(
      #13#27'[K%d of %d done, %d running, %d failed',
      [Finished, Length(FHosts), FRunning, FResult.Failed + FResult.Unreachable]
    )
  );
  FHasStatus := True;
end;

procedure TFleet.HideStatus;
begin
  if FHasStatus then
    Write(ErrOutput, #13#27'[K');
  FHasStatus := False;
end;

procedure TFleet.Tell(const Host: THost; const Text: string; IsBad: Boolean);
begin
  for var I := 0 to High(FGroups) do
    if (FGroups[I].Text = Text) and (FGroups[I].IsBad = IsBad) then
    begin
      FGroups[I].Names := FGroups[I].Names + [Host.Name];
      Exit;
    end;
  var Group := Default(TGroup);
  Group.Text := Text;
  Group.Names := [Host.Name];
  Group.IsBad := IsBad;
  FGroups := FGroups + [Group];
end;

procedure TFleet.RunOne(const Host: THost);
begin
  Inc(FRunning);
  ShowStatus;
  var IsAlone := Length(FHosts) = 1;
  var Log := TFileStream.Create(TPath.Combine(FLogs, Host.Name + '.log'), fmCreate);
  var Told := '';
  var Outcome := FErrand.SetUp(
    Host,
    procedure(Report: TReport)
    begin
      Log.WriteText(Report.Text + #10);
      if IsAlone then
        WriteLn(Report.Text)
        // What is as it should be is not worth a line for each of a hundred hosts
      else if (Report.State <> 'ok') and (Report.State <> 'running') and
          (Length(Told) < LongestTold) then
        Told := Told + Report.Text + #10;
    end
  );
  var Summary := '';
  if (Outcome.Outcome = TOutcome.Done) or (Outcome.Message = '') then
    Summary := Outcome.Summary.Text(FOptions.Mode)
  else
    Summary := Outcome.Message;
  Log.WriteText(#10 + Summary + #10);
  Log.Close;
  Dec(FRunning);
  case Outcome.Outcome of
    TOutcome.Done: Inc(FResult.Done);
    TOutcome.Failed: Inc(FResult.Failed);
    TOutcome.Unreachable: Inc(FResult.Unreachable);
  end;
  if Outcome.Summary.Changed + Outcome.Summary.Open > 0 then
    Inc(FResult.Changed);
  if IsAlone then
  begin
    if Told <> '' then
      WriteLn;
    if Outcome.Outcome = TOutcome.Done then
      WriteLn(#10 + Summary)
    else
      WriteLn(ErrOutput, #10 + Host.Name + ': ' + Summary);
    Exit;
  end;
  HideStatus;
  WriteLn(Format('%-20s %s', [Host.Name, Summary.Split([#10])[0]]));
  Tell(
    Host,
    Told + IfThen(Outcome.Message <> '', Outcome.Message + #10),
    Outcome.Outcome <> TOutcome.Done
  );
  ShowStatus;
end;

procedure TFleet.RunMany(const Hosts: TArray<THost>);
begin
  var Slots := TSemaphore.Create(FOptions.Parallel);
  TTask.Group(
    procedure(Group: TTaskGroup)
    begin
      for var Host in Hosts do
      begin
        Slots.Acquire;
        if (FOptions.MaxFailures > 0) and
            (FResult.Failed + FResult.Unreachable >= FOptions.MaxFailures) then
        begin
          Slots.Release;
          Break;
        end;
        var Present := Host;
        Group.Future(
          procedure
          begin
            RunOne(Present);
            Slots.Release;
          end
        );
      end;
    end
  );
end;

function Names(const Group: TGroup): string;
begin
  Result := string.Join(', ', Group.Names[0..NamesToShow - 1]);
  if Length(Group.Names) > NamesToShow then
    Result := Result + Format(' and %d more', [Length(Group.Names) - NamesToShow]);
end;

// First what is all right, so that the failures are at the end, where one looks
procedure TFleet.ShowGroups;
begin
  for var IsBad in [False, True] do
    for var Group in FGroups do
      if (Group.IsBad = IsBad) and (Group.Text <> '') then
      begin
        WriteLn;
        WriteLn('--- ' + Names(Group));
        WriteLn(Group.Text.TrimRight);
      end;
end;

function SetUpHosts(
  const Project: TProject;
  const Hosts: TArray<THost>;
  const Transport: ITransport;
  const Options: TFleetOptions
): TFleetResult;
begin
  var Fleet := TFleet.Create;
  Fleet.FErrand := TErrand.Create(Project, Options.Mode, Transport);
  Fleet.FErrand.Task := Options.Task;
  Fleet.FOptions := Options;
  Fleet.FHosts := Hosts;
  Fleet.FLogs := NewLogs;
  var First := Length(Hosts);
  if (Options.First > 0) and (Options.First < First) then
    First := Options.First;
  Fleet.RunMany(Hosts[0..First - 1]);
  if (First < Length(Hosts)) and (Fleet.FResult.Failed + Fleet.FResult.Unreachable = 0) then
    Fleet.RunMany(Hosts[First..]);
  Fleet.HideStatus;
  Result := Fleet.FResult;
  Result.NotTried := Length(Hosts) - Result.Done - Result.Failed - Result.Unreachable;
  Fleet.FResult := Result;
  if Length(Hosts) > 1 then
  begin
    Fleet.ShowGroups;
    WriteLn;
    var Parts: TArray<string> := [Result.Done.ToString + ' done'];
    if Result.Failed > 0 then
      Parts := Parts + [Result.Failed.ToString + ' failed'];
    if Result.Unreachable > 0 then
      Parts := Parts + [Result.Unreachable.ToString + ' not reached'];
    if Result.NotTried > 0 then
      Parts := Parts + [Result.NotTried.ToString + ' not tried'];
    WriteLn(
      Format(
        '%d hosts: %s; %d with changes',
        [Length(Hosts), string.Join(', ', Parts), Result.Changed]
      )
    );
  end;
  if Result.Failed + Result.Unreachable > 0 then
    WriteLn(ErrOutput, 'All of the output is in ' + Fleet.FLogs);
end;

end.
