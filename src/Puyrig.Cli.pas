// The commands of the program. Each returns its exit code
unit Puyrig.Cli;

interface

const
  ExitFailed = 1;
  ExitUsage = 2;
  ExitUnreachable = 3;
  ExitWouldChange = 4;

function RunCommandLine(const Args: TArray<string>): Integer;

implementation

uses
  Puy.CommandLine,
  Puy.OS,
  Puy.Paths,
  Puyrig.Agent,
  Puyrig.Common,
  Puyrig.Fields,
  Puyrig.Fleet,
  Puyrig.Host,
  Puyrig.Project,
  Puyrig.Runner,
  Puyrig.State,
  Puyrig.Steps,
  Puyrig.Transport,
  System.IOUtils,
  System.SysUtils;

type
  // Ends the program with a text for the user: help, or what is wrong with the arguments
  EUsage = class(Exception)
  public
    ExitCode: Integer;
    constructor Create(const Text: string; AExitCode: Integer);
  end;

  TCheckOptions = record
    [ValueName('DIRECTORY')]
    [Help('the project, instead of the present directory')]
    Project: string;
  end;

  TPlanOptions = record
    [Positional]
    [ValueName('HOST')]
    [Help('names of hosts or tag:NAME; with --local the roles to use')]
    Name: TArray<string>;
    [Help('set up this computer, without SSH')]
    Local: Boolean;
    [ArgName('set')]
    [ValueName('NAME=VALUE')]
    [Help('another value for a variable (repeatable)')]
    Values: TArray<string>;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('how many hosts at the same time (default: 20)')]
    Parallel: Integer;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('so many hosts first, and the others only if these are all right')]
    First: Integer;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('begin with no other host after so many failures')]
    MaxFailures: Integer;
    [Help('end with exit code 4 if there is something to change')]
    FailOnChange: Boolean;
    [ValueName('DIRECTORY')]
    [Help('the project, instead of the present directory')]
    Project: string;
  end;

  TApplyOptions = record
    [Help('all hosts of the project')]
    All: Boolean;
    [Positional]
    [ValueName('HOST')]
    [Help('names of hosts or tag:NAME; with --local the roles to use')]
    Name: TArray<string>;
    [Help('set up this computer, without SSH')]
    Local: Boolean;
    [ArgName('set')]
    [ValueName('NAME=VALUE')]
    [Help('another value for a variable (repeatable)')]
    Values: TArray<string>;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('how many hosts at the same time (default: 20)')]
    Parallel: Integer;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('so many hosts first, and the others only if these are all right')]
    First: Integer;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('begin with no other host after so many failures')]
    MaxFailures: Integer;
    [ValueName('DIRECTORY')]
    [Help('the project, instead of the present directory')]
    Project: string;
  end;

  TRunOptions = record
    [Positional]
    [ValueName('TASK')]
    [Help('the name of one of tasks/NAME.toml')]
    Task: string;
    [Positional]
    [ValueName('HOST')]
    [Help('names of hosts or tag:NAME, instead of all that the task names')]
    Host: TArray<string>;
    [Help('all hosts, for a task that names none')]
    All: Boolean;
    [Help('run it on this computer, without SSH')]
    Local: Boolean;
    [Help('only show what it would do')]
    Plan: Boolean;
    [ArgName('set')]
    [ValueName('NAME=VALUE')]
    [Help('another value for a variable (repeatable)')]
    Values: TArray<string>;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('how many hosts at the same time, unless the task has `serial` (default: 20)')]
    Parallel: Integer;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('so many hosts first, and the others only if these are all right')]
    First: Integer;
    [Range(1, 1000)]
    [ValueName('NUMBER')]
    [Help('begin with no other host after so many failures')]
    MaxFailures: Integer;
    [ValueName('DIRECTORY')]
    [Help('the project, instead of the present directory')]
    Project: string;
  end;

const
  DefaultParallel = 20;
  GeneralHelp = '''
    puyrig brings a computer into the state that a project describes.

    Usage: puyrig COMMAND [OPTIONS]

    Commands:
      check                    look for mistakes in the project, without a target
      hosts                    list the hosts of the project
      plan [HOST...]           show what `apply` would change; all hosts by default
      apply [HOST...]          change what is not as described; --all for all hosts
      run TASK [HOST...]       run a task, such as a deployment: tasks/TASK.toml
      plan --local [ROLE...]   the same for this computer, without SSH
      apply --local [ROLE...]
      version                  show the version

    A HOST is the name of one in puyrig.toml, or tag:NAME for all with this tag.

    `puyrig COMMAND --help` shows the options. The project is the directory with puyrig.toml.

    Exit codes: 0 success, 1 a step failed, 2 a mistake in the project or the arguments,
    3 a host could not be reached, 4 `plan --fail-on-change` has found something to change.
    ''';

constructor EUsage.Create(const Text: string; AExitCode: Integer);
begin
  inherited Create(Text);
  ExitCode := AExitCode;
end;

function Parse<T>(const Command: string; const Args: TArray<string>): T;
begin
  var Outcome: TCommandLineResult;
  if TCommandLine.TryParse<T>(Args, Result, Outcome) then
    Exit;
  // The help does not know that there are commands
  var Text := Outcome.Text.Replace('Usage: puyrig ', 'Usage: puyrig ' + Command + ' ');
  raise EUsage.Create(Text.TrimRight, Outcome.ExitCode);
end;

procedure RefuseProblems(const Problems: TProblems);
begin
  var Count := Length(Problems.Texts);
  if Count = 0 then
    Exit;
  raise EUsage.Create(
    string.Join(#10, Problems.Texts) + #10 +
        Format('%d %s; nothing was changed', [Count, IfThen(Count = 1, 'problem', 'problems')]),
    ExitUsage
  );
end;

function Load(const Directory: string): TProject;
begin
  try
    Result := TProject.Create(IfThen(Directory = '', '.', Directory));
  except
    on E: EPuyrig do
      raise EUsage.Create('error: ' + E.Message, ExitUsage);
  end;
end;

function CheckProject(const Args: TArray<string>): Integer;
begin
  var Project := Load(Parse<TCheckOptions>('check', Args).Project);
  RefuseProblems(Project.Problems);
  WriteLn('no problems found');
  Result := 0;
end;

procedure SetVariables(const Project: TProject; const Values: TArray<string>);
begin
  for var Text in Values do
  begin
    var Split := Text.IndexOf('=');
    if Split < 1 then
      raise EUsage.Create('error: `--set ' + Text + '`: use NAME=VALUE', ExitUsage);
    var Name := Text.Substring(0, Split);
    if not Project.SetVariable(Name, Text.Substring(Split + 1)) then
      raise EUsage.Create(
        'error: there is no variable `' + Name + '` in the project; give it a value there first',
        ExitUsage
      );
  end;
end;

function Names(const Roles: TArray<TRole>): string;
begin
  Result := '';
  for var Role in Roles do
    Result := Result + ' ' + Role.Name;
  if Result = '' then
    Result := ' none';
end;

function SetUpHere(
  const Project: TProject;
  const Options: TPlanOptions;
  Mode: TMode;
  const Task: TRole
): Integer; forward;

function SetUpLocal(
  const Project: TProject;
  const Options: TPlanOptions;
  Mode: TMode
): Integer;
begin
  for var Name in Options.Name do
    if Project.FindRole(Name) = nil then
      raise EUsage.Create(
        'error: there is no role `' + Name + '`; there are:' + Names(Project.Roles),
        ExitUsage
      );
  if (Length(Options.Name) = 0) and (Length(Project.Steps) = 0) then
    raise EUsage.Create(
      'error: puyrig.toml has no steps; name the roles to use. There are:' + Names(Project.Roles),
      ExitUsage
    );

  Result := SetUpHere(Project, Options, Mode, nil);
end;

function SetUpHere(
  const Project: TProject;
  const Options: TPlanOptions;
  Mode: TMode;
  const Task: TRole
): Integer;
begin
  var Target := TTarget.Create;
  Target.Platform := LocalPlatform(GetHostName);
  Target.ProjectDirectory := Project.Directory;
  Target.Secrets := Project.Secrets;
  Target.State := TState.Create(TPath.Combine(Target.Platform.StateDirectory, 'state.json'));
  var Problems := TProblems.Create;
  var Steps := Project.StepsFor(Options.Name, nil, Target, Problems, Task);
  RefuseProblems(Problems);

  var Lock: TFileLock := nil;
  if (Mode = TMode.Apply) and not TFileLock.TryAcquire(Target.Platform.LockPath, Lock) then
    raise EPuyrig.Create('another puyrig is setting up this computer; try again when it is done');
  var Summary := RunSteps(
    Steps,
    Target,
    Mode,
    procedure(Report: TReport)
    begin
      WriteLn(Report.Text);
    end
  );
  if Lock <> nil then
    Lock.Release;
  WriteLn;
  WriteLn(Summary.Text(Mode));
  if Summary.Failed then
  begin
    WriteLn(
      ErrOutput,
      IfThen(
        Summary.Undone > 0,
        'Correct the project: these steps would change something each time.',
        'Correct the cause and run the same command again: what is done already stays as it is.'
      )
    );
    Exit(ExitFailed);
  end;
  Result := 0;
  if Options.FailOnChange and (Summary.Changed + Summary.Open > 0) then
    Result := ExitWouldChange;
end;

function ChooseHosts(const Project: TProject; const Names: TArray<string>): TArray<THost>;
begin
  if Length(Names) = 0 then
    Exit(Project.Hosts);
  Result := Project.ChooseHosts(Names);
  var Unknown := Project.UnknownHost(Names);
  if Unknown <> '' then
    raise EUsage.Create(
      'error: there is no host `' + Unknown + '` in the project; `puyrig hosts` lists them',
      ExitUsage
    );
end;

function Send(
  const Project: TProject;
  const Hosts: TArray<THost>;
  const Options: TPlanOptions;
  Mode: TMode;
  const Task: TRole
): Integer;
begin
  var Fleet := Default(TFleetOptions);
  Fleet.Mode := Mode;
  Fleet.Task := Task;
  Fleet.First := Options.First;
  Fleet.MaxFailures := Options.MaxFailures;
  Fleet.Parallel := Options.Parallel;
  if (Task <> nil) and (Task.Serial > 0) then
  begin
    Fleet.Parallel := Task.Serial;
    Fleet.MaxFailures := 1;
  end;
  if Fleet.Parallel = 0 then
    Fleet.Parallel := Project.Parallel;
  if Fleet.Parallel = 0 then
    Fleet.Parallel := DefaultParallel;
  var Outcome := SetUpHosts(Project, Hosts, TSshTransport.Create, Fleet);
  if Outcome.Failed > 0 then
    Exit(ExitFailed);
  if Outcome.Unreachable > 0 then
    Exit(ExitUnreachable);
  Result := 0;
  if Options.FailOnChange and (Outcome.Changed > 0) then
    Result := ExitWouldChange;
end;

function HostNamesOf(const Hosts: TArray<THost>): TArray<string>;
begin
  Result := nil;
  for var Host in Hosts do
    Result := Result + [Host.Name];
end;

function SetUpRemote(
  const Project: TProject;
  const Options: TPlanOptions;
  Mode: TMode;
  MayTakeAll: Boolean
): Integer;
begin
  if Length(Project.Hosts) = 0 then
    raise EUsage.Create(
      'error: the project has no hosts; add one as [hosts.NAME], or use --local to set up this computer',
      ExitUsage
    );
  var Hosts := ChooseHosts(Project, Options.Name);
  if (Length(Options.Name) = 0) and (Length(Hosts) > 1) and not MayTakeAll then
    raise EUsage.Create(
      Format(
        'error: the project has %d hosts; name those to set up, or use --all',
        [Length(Hosts)]
      ),
      ExitUsage
    );
  Result := Send(Project, Hosts, Options, Mode, nil);
end;

function SetUp(const Options: TPlanOptions; Mode: TMode; MayTakeAll: Boolean): Integer;
begin
  if Options.Local and (Options.Parallel + Options.First + Options.MaxFailures > 0) then
    raise EUsage.Create(
      'error: --parallel, --first and --max-failures are for hosts, not for --local',
      ExitUsage
    );
  var Project := Load(Options.Project);
  RefuseProblems(Project.Problems);
  SetVariables(Project, Options.Values);
  if Options.Local then
    Result := SetUpLocal(Project, Options, Mode)
  else
    Result := SetUpRemote(Project, Options, Mode, MayTakeAll);
end;

// What a task has to do on this computer, before there is any target
procedure RunLocalSteps(const Project: TProject; const Task: TRole; Mode: TMode);
begin
  if Length(Task.LocalSteps) = 0 then
    Exit;
  var Target := TTarget.Create;
  Target.Platform := TNoPlatform.Create;
  Target.ProjectDirectory := Project.Directory;
  Target.Secrets := Project.Secrets;
  var Summary := RunSteps(
    Project.LocalStepsOf(Task, Target, Project.Problems),
    Target,
    Mode,
    procedure(Report: TReport)
    begin
      WriteLn('local: ' + Report.Text);
    end
  );
  if Summary.Failed then
    raise EPuyrig.Create('a command of [[local]] failed; no server was touched');
  WriteLn;
end;

function RunTask(const Args: TArray<string>): Integer;
begin
  var Given := Parse<TRunOptions>('run', Args);
  var Project := Load(Given.Project);
  RefuseProblems(Project.Problems);
  var Task := Project.FindTask(Given.Task);
  if Task = nil then
    raise EUsage.Create(
      IfThen(
        Given.Task = '',
        'error: name a task',
        'error: there is no task `' + Given.Task + '`'
      ) +
          '; there are:' + Names(Project.Tasks),
      ExitUsage
    );
  SetVariables(Project, Given.Values);
  var Options := Default(TPlanOptions);
  Options.Parallel := Given.Parallel;
  Options.First := Given.First;
  Options.MaxFailures := Given.MaxFailures;
  var Mode := TMode.Apply;
  if Given.Plan then
    Mode := TMode.Plan;

  var Hosts: TArray<THost> := nil;
  if Given.Local then
  begin
    if Given.All or (Length(Given.Host) > 0) then
      raise EUsage.Create('error: name either hosts or --local', ExitUsage);
  end
  else
  begin
    var Usual := ChooseHosts(Project, Task.HostNames);
    if Length(Given.Host) > 0 then
    begin
      Hosts := ChooseHosts(Project, Given.Host);
      // Such as a deployment of the web servers on that of the database
      for var Host in Hosts do
        if not Contains(HostNamesOf(Usual), Host.Name) then
          raise EUsage.Create(
            'error: `' + Host.Name + '` is not one of the hosts in tasks/' + Task.Name + '.toml',
            ExitUsage
          );
    end
    else
      Hosts := Usual;
    if Length(Hosts) = 0 then
      raise EUsage.Create(
        'error: the project has no hosts; use --local for this computer',
        ExitUsage
      );
    if (Length(Hosts) > 1) and (Length(Given.Host) + Length(Task.HostNames) = 0) and
        not Given.All then
      raise EUsage.Create(
        Format(
          'error: neither you nor the task say where; name some of the %d hosts, or use --all',
          [Length(Hosts)]
        ),
        ExitUsage
      );
  end;
  RunLocalSteps(Project, Task, Mode);
  if Given.Local then
    Result := SetUpHere(Project, Options, Mode, Task)
  else
    Result := Send(Project, Hosts, Options, Mode, Task);
end;

function ListHosts(const Args: TArray<string>): Integer;
begin
  var Project := Load(Parse<TCheckOptions>('hosts', Args).Project);
  RefuseProblems(Project.Problems);
  for var Host in Project.Hosts do
    WriteLn(
      Format(
        '%-20s %-30s %s%s',
        [
          Host.Name,
          Host.Address,
          string.Join(', ', Host.Roles),
          IfThen(Length(Host.Tags) > 0, '  (' + string.Join(', ', Host.Tags) + ')')
        ]
      )
          .TrimRight
    );
  Result := 0;
end;

function Plan(const Args: TArray<string>): Integer;
begin
  Result := SetUp(Parse<TPlanOptions>('plan', Args), TMode.Plan, True);
end;

function Apply(const Args: TArray<string>): Integer;
begin
  var Given := Parse<TApplyOptions>('apply', Args);
  if Given.All and (Given.Local or (Length(Given.Name) > 0)) then
    raise EUsage.Create(
      'error: --all is all there is to say; leave out the names and --local',
      ExitUsage
    );
  var Options := Default(TPlanOptions);
  Options.Name := Given.Name;
  Options.Parallel := Given.Parallel;
  Options.First := Given.First;
  Options.MaxFailures := Given.MaxFailures;
  Options.Local := Given.Local;
  Options.Values := Given.Values;
  Options.Project := Given.Project;
  Result := SetUp(Options, TMode.Apply, Given.All);
end;

function Dispatch(const Args: TArray<string>): Integer;
begin
  if Length(Args) = 0 then
    raise EUsage.Create(GeneralHelp, ExitUsage);
  var Rest := Args[1..];
  case Args[0] of
    'help', '--help', '-h': raise EUsage.Create(GeneralHelp, 0);
    'version', '--version', '-V':
    begin
      WriteLn('puyrig ' + AppVersion);
      Result := 0;
    end;
    'check': Result := CheckProject(Rest);
    'hosts': Result := ListHosts(Rest);
    // Started by the bootstrap script on a target
    'agent': Result := RunAgent;
    'plan': Result := Plan(Rest);
    'apply': Result := Apply(Rest);
    'run': Result := RunTask(Rest);
  else
    raise EUsage.Create(
      Format('error: unknown command `%s`'#10'Try `puyrig --help`.', [Args[0]]),
      ExitUsage
    );
  end;
end;

function RunCommandLine(const Args: TArray<string>): Integer;
begin
  try
    Result := Dispatch(Args);
  except
    on E: EUsage do
    begin
      if E.ExitCode = 0 then
        WriteLn(E.Message)
      else
        WriteLn(ErrOutput, E.Message);
      Result := E.ExitCode;
    end;
    // Failures of files and other programs are explained by their message
    on E: Exception do
    begin
      WriteLn(ErrOutput, 'error: ' + PlainText(E.Message));
      Result := ExitFailed;
    end;
  end;
end;

end.
