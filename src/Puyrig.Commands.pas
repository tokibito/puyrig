// Steps that run a command: command and shell
unit Puyrig.Commands;

interface

uses
  Puy.Process,
  Puyrig.Fields,
  Puyrig.Steps,
  System.SysUtils;

type
  TRunResult = record
    Status: TExitStatus;
    Output: string;
  end;

  TCommandStep = class(TStep)
  private
    FArguments: TArray<string>;
    FDirectory: string;
    FUser: string;
    FVariables: TArray<TNamedText>;
    FInput: TNamedText;
    FCreates: string;
    FUnless: string;
    FOnlyIf: string;
    FIsHere: Boolean;
    FIsTask: Boolean;
    function Prepare(const Arguments: TArray<string>; const Target: TTarget): TCommand;
    function Succeeds(const Script: string; const Target: TTarget): Boolean;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
  end;

// Runs a command with its output in one stream, of which it returns the end. Does not wait for
// programs that the command leaves in the background
function RunToTheEnd(const Command: TCommand; const Input: string): TRunResult;

// The output of a program of the system in English, or an exception with what it said
function Ask(const Name: string; const Args: TArray<string>): string;
// The same, but a failure only makes the result empty
function TryAsk(const Name: string; const Args: TArray<string>): string;
// To change something. Raises with the end of the output
procedure Tell(const Name: string; const Args: TArray<string>; const Input: string = '');
// For a title: the beginning
function FirstLine(const Text: string): string;
// The last lines, as part of a message
function LastLines(const Output: string): string;

implementation

uses
  Puy.Tasks,
  Puyrig.Common,
  Puyrig.Platform,
  System.IOUtils;

const
  LongestOutput = 64 * 1024;
  LinesOnFailure = 30;
  // How long the output may stay open after the end of the command
  Lingering = 1000;

function RunToTheEnd(const Command: TCommand; const Input: string): TRunResult;
begin
  var Child := Command.Stdin(TStdio.Pipe)
      .Stdout(TStdio.Pipe)
      .Stderr(TStdio.ToStdout)
      .NewProcessGroup
      .Spawn;
  var Kept: TBytes := nil;
  var Reading := TTask.Detached(
    procedure
    begin
      var Buffer: TBytes;
      SetLength(Buffer, 16384);
      try
        while True do
        begin
          var Count := Child.Stdout.Read(Buffer, Length(Buffer));
          if Count = 0 then
            Break;
          Kept := Kept + Buffer[0..Count - 1];
          if Length(Kept) > 2 * LongestOutput then
            Kept := Kept[Length(Kept) - LongestOutput..];
        end;
      except
        // Ctrl+C reaches the main task, too, which ends the program
        on E: EInterrupted do
          Exit;
      end;
    end
  );
  // TCommand.Input is only for Output and Status
  var Writing := TTask.Detached(
    procedure
    begin
      try
        var Data := TEncoding.UTF8.GetBytes(Input);
        Child.Stdin.WriteBuffer(Data, Length(Data));
        Child.Stdin.Close;
      except
        // The command does not have to read it
        on E: EInOutError do
          Exit;
      end;
    end
  );
  var Status: TExitStatus;
  try
    Status := Child.Wait;
  except
    // Ctrl+C, which the child does not get, as it has a process group of its own
    Child.TerminateGroup;
    raise;
  end;
  if TTask.Select([Reading, TTask.After(Lingering)]) = 1 then
    Reading.Cancel;
  Writing.Cancel;
  if Length(Kept) > LongestOutput then
    Kept := Kept[Length(Kept) - LongestOutput..];
  Result := Default(TRunResult);
  Result.Status := Status;
  Result.Output := PlainText(TEncoding.UTF8.GetString(Kept));
end;

function LastLines(const Output: string): string;
begin
  var Lines := Output.TrimRight.Split([#10]);
  if Length(Lines) > LinesOnFailure then
    Lines := ['...'] + Lines[Length(Lines) - LinesOnFailure..];
  Result := string.Join(#10, Lines);
end;

function Ask(const Name: string; const Args: TArray<string>): string;
begin
  var Found := TCommand.Create(Name)
      .Args(Args)
      .Env('LC_ALL', 'C.UTF-8')
      .Stdin(TStdio.Null)
      .Output(False);
  if not Found.Status.Success then
    raise EPuyrig.Create(
      '`' + Name + '` failed (' + Found.Status.ToString + ')'#10 + LastLines(Found.StderrText)
    );
  Result := Found.StdoutText;
end;

function TryAsk(const Name: string; const Args: TArray<string>): string;
begin
  var Found := TCommand.Create(Name)
      .Args(Args)
      .Env('LC_ALL', 'C.UTF-8')
      .Stdin(TStdio.Null)
      .Output(False);
  Result := IfThen(Found.Status.Success, Found.StdoutText);
end;

procedure Tell(const Name: string; const Args: TArray<string>; const Input: string = '');
begin
  var Run := RunToTheEnd(TCommand.Create(Name).Args(Args).Env('LC_ALL', 'C.UTF-8'), Input);
  if not Run.Status.Success then
    raise EPuyrig.Create(
      '`' + Name + '` failed (' + Run.Status.ToString + ')'#10 + LastLines(Run.Output)
    );
end;

function FirstLine(const Text: string): string;
begin
  Result := Text.Trim;
  var Break_ := Result.IndexOf(#10);
  if Break_ >= 0 then
    Result := Result.Substring(0, Break_).TrimRight + ' ...';
  if Length(Result) > 70 then
    Result := Result.Substring(0, 70) + '...';
end;

procedure TCommandStep.Read(const Fields: TFields; const Target: TTarget);
begin
  if Fields.Has('shell') then
  begin
    var Script := Fields.Needed('shell');
    // -e: a script of several lines stops at the first that fails
    FArguments := ['sh', '-e', '-c', Script];
    Title := 'shell ' + FirstLine(Script);
  end
  else
  begin
    FArguments := Fields.Texts('command');
    if (Length(FArguments) = 0) or (FArguments[0] = '') then
      Fields.Wrong('command', 'write the program and its arguments, such as ["make", "install"]');
    Title := 'command ' + FirstLine(string.Join(' ', FArguments));
  end;
  FIsHere := Fields.Scope.IsHere;
  FIsTask := Fields.Scope.IsTask;
  if FIsHere then
  begin
    // In the project
    FDirectory := Fields.Text('dir');
    if TPath.IsPathRooted(FDirectory) or
        Contains(FDirectory.Replace('\', '/').Split(['/']), '..') then
      Fields.Wrong('dir', 'a directory of the project, without `..`');
    FDirectory := Target.FileOf(FDirectory);
    if Fields.Has('run_as') then
      Fields.Wrong('run_as', '[[local]] runs as you');
  end
  else
  begin
    if Fields.Has('dir') then
      FDirectory := Fields.PathText('dir');
    FUser := Fields.Text('run_as');
  end;
  FVariables := Fields.NamedTexts('env');
  FInput := Fields.SecretOrText('stdin');
  if Fields.Has('creates') then
    FCreates := Fields.PathText('creates');
  if Fields.Has('unless') then
    FUnless := Fields.Needed('unless');
  if Fields.Has('only_if') then
    FOnlyIf := Fields.Needed('only_if');
  Always := Fields.Flag('always');
  var HasCondition := Fields.Has('creates') or Fields.Has('unless') or Fields.Has('only_if');
  if Always and HasCondition then
    Fields.Wrong('always', 'not together with `creates`, `unless` or `only_if`');
  if FIsTask and not HasCondition then
    Always := True;
  if not Always and not HasCondition then
    Fields.Wrong(
      '',
      'a command needs `creates`, `unless` or `only_if`, which tell whether it still has to run; ' +
          'write always = true if it is to run each time'
    );
end;

function ValueOf(const Text: TNamedText; const Target: TTarget): string;
begin
  if Text.Secret = '' then
    Result := Text.Text
  else
    Result := Target.Secrets.Value(Text.Secret);
end;

function TCommandStep.Prepare(
  const Arguments: TArray<string>;
  const Target: TTarget
): TCommand;
begin
  if (FDirectory <> '') and not TDirectory.Exists(FDirectory) then
    raise EPuyrig.Create('there is no directory `' + FDirectory + '` to run the command in');
  Result := TCommand.Create(Arguments[0]).Args(Arguments[1..]);
  if FDirectory <> '' then
    Result.Dir(FDirectory);
  if FUser <> '' then
  begin
    var Home := Target.Platform.HomeOf(FUser);
    Result.User(FUser).Env('HOME', Home).Env('USER', FUser).Env('LOGNAME', FUser);
    // The present one may be closed to the user
    if FDirectory = '' then
      Result.Dir(IfThen(TDirectory.Exists(Home), Home, '/'));
  end;
  for var Variable in FVariables do
    Result.Env(Variable.Name, ValueOf(Variable, Target));
end;

function TCommandStep.Succeeds(const Script: string; const Target: TTarget): Boolean;
begin
  Result := RunToTheEnd(Prepare(['sh', '-c', Script], Target), '').Status.Success;
end;

function TCommandStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if Always then
  begin
    AddChange(Result, IfThen(FIsTask, 'run it', 'run it, as each time'));
    Exit;
  end;
  if (FCreates <> '') and (TFile.Exists(FCreates) or TDirectory.Exists(FCreates)) then
    Exit;
  if (FUnless <> '') and Succeeds(FUnless, Target) then
    Exit;
  if (FOnlyIf <> '') and not Succeeds(FOnlyIf, Target) then
    Exit;
  var Reasons: TArray<string> := nil;
  if FCreates <> '' then
    Reasons := Reasons + ['there is no ' + FCreates];
  if FUnless <> '' then
    Reasons := Reasons + ['`unless` fails'];
  if FOnlyIf <> '' then
    Reasons := Reasons + ['`only_if` succeeds'];
  AddChange(Result, 'run it, as ' + string.Join(' and ', Reasons));
end;

procedure TCommandStep.Apply(const Target: TTarget);
begin
  var Run := RunToTheEnd(Prepare(FArguments, Target), ValueOf(FInput, Target));
  if Run.Status.Success then
  begin
    // A task may be there just to look at something
    if FIsTask then
      Output := Run.Output.TrimRight;
    Exit;
  end;
  raise EPuyrig.Create(
    'the command failed (' + Run.Status.ToString + ')' +
        IfThen(Run.Output.Trim <> '', #10 + LastLines(Run.Output))
  );
end;

end.
