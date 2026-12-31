// The commands of the program. Each returns its exit code
unit Puyrig.Cli;

interface

const
  ExitFailed = 1;
  ExitUsage = 2;
  ExitWouldChange = 4;

function RunCommandLine(const Args: TArray<string>): Integer;

implementation

uses
  Puy.CommandLine,
  Puy.Paths,
  Puyrig.Common,
  Puyrig.Fields,
  Puyrig.Host,
  Puyrig.Project,
  Puyrig.Runner,
  Puyrig.State,
  Puyrig.Steps,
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
    [ValueName('ROLE')]
    [Help('the roles to use, besides the steps in puyrig.toml')]
    Role: TArray<string>;
    [Help('set up this computer')]
    Local: Boolean;
    [ArgName('set')]
    [ValueName('NAME=VALUE')]
    [Help('another value for a variable (repeatable)')]
    Values: TArray<string>;
    [Help('end with exit code 4 if there is something to change')]
    FailOnChange: Boolean;
    [ValueName('DIRECTORY')]
    [Help('the project, instead of the present directory')]
    Project: string;
  end;

  TApplyOptions = record
    [Positional]
    [ValueName('ROLE')]
    [Help('the roles to use, besides the steps in puyrig.toml')]
    Role: TArray<string>;
    [Help('set up this computer')]
    Local: Boolean;
    [ArgName('set')]
    [ValueName('NAME=VALUE')]
    [Help('another value for a variable (repeatable)')]
    Values: TArray<string>;
    [ValueName('DIRECTORY')]
    [Help('the project, instead of the present directory')]
    Project: string;
  end;

const
  GeneralHelp = '''
    puyrig brings a computer into the state that a project describes.

    Usage: puyrig COMMAND [OPTIONS]

    Commands:
      check                    look for mistakes in the project, without a target
      plan --local [ROLE...]   show what `apply` would change
      apply --local [ROLE...]  change what is not as described
      version                  show the version

    `puyrig COMMAND --help` shows the options. The project is the directory with puyrig.toml.

    Exit codes: 0 success, 1 a step failed, 2 a mistake in the project or the arguments,
    4 `plan --fail-on-change` has found something to change.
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

function SetUp(
  const Options: TPlanOptions;
  Mode: TMode
): Integer;
begin
  if not Options.Local then
    raise EUsage.Create(
      'error: puyrig cannot use SSH yet; use --local to set up this computer',
      ExitUsage
    );
  var Project := Load(Options.Project);
  RefuseProblems(Project.Problems);
  SetVariables(Project, Options.Values);
  for var Name in Options.Role do
    if Project.FindRole(Name) = nil then
      raise EUsage.Create(
        'error: there is no role `' + Name + '`; there are:' + Names(Project.Roles),
        ExitUsage
      );
  if (Length(Options.Role) = 0) and (Length(Project.Steps) = 0) then
    raise EUsage.Create(
      'error: puyrig.toml has no steps; name the roles to use. There are:' + Names(Project.Roles),
      ExitUsage
    );

  var Target := TTarget.Create;
  Target.Platform := LocalPlatform;
  Target.ProjectDirectory := Project.Directory;
  Target.Secrets := Project.Secrets;
  Target.State := TState.Create(TPath.Combine(Target.Platform.StateDirectory, 'state.json'));
  var Problems := TProblems.Create;
  var Steps := Project.StepsFor(Options.Role, nil, Target, Problems);
  RefuseProblems(Problems);

  var Lock: TFileLock := nil;
  if (Mode = TMode.Apply) and not TFileLock.TryAcquire(Target.Platform.LockPath, Lock) then
    raise EPuyrig.Create('another puyrig is setting up this computer; try again when it is done');
  var Summary := RunSteps(
    Steps,
    Target,
    Mode,
    procedure(Line: string)
    begin
      WriteLn(Line);
    end
  );
  if Lock <> nil then
    Lock.Release;
  WriteLn;
  WriteLn(Summary.Text(Mode, Length(Steps)));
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

function Plan(const Args: TArray<string>): Integer;
begin
  Result := SetUp(Parse<TPlanOptions>('plan', Args), TMode.Plan);
end;

function Apply(const Args: TArray<string>): Integer;
begin
  var Given := Parse<TApplyOptions>('apply', Args);
  var Options := Default(TPlanOptions);
  Options.Role := Given.Role;
  Options.Local := Given.Local;
  Options.Values := Given.Values;
  Options.Project := Given.Project;
  Result := SetUp(Options, TMode.Apply);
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
    'plan': Result := Plan(Rest);
    'apply': Result := Apply(Rest);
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
