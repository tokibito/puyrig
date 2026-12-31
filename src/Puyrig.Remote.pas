// Sets up one host through a single connection: a short script finds out what is there, takes the program for
// the target if it is not there yet, and starts it, and from then on this program and that one talk
unit Puyrig.Remote;

interface

uses
  Puy.Tasks,
  Puyrig.Fields,
  Puyrig.Project,
  Puyrig.Runner,
  Puyrig.Secrets,
  Puyrig.Transport,
  System.SysUtils;

type
  TOutcome = (Done, Failed, Unreachable, NotTried);

  TResult = record
    Outcome: TOutcome;
    // Of a host that was reached and whose steps have run
    Summary: TSummary;
    // Why it is not Done, unless that is in the reports
    Message: string;
  end;

  // The programs for the targets, which are part of this one
  TPrograms = class(TRefObject)
  private
    FNames: TArray<string>;
    FPacked: TArray<TBytes>;
  public
    // Raises EPuyrig if this puyrig was built without them. Name is such as linux-x64
    function HashOf(const Name: string): string;
    // Packed with gzip
    function Get(const Name: string): TBytes;
  end;

  // A password for sudo goes to one host first. Only when that has taken it do the others get it, so that a
  // typing error does not lock a hundred accounts
  TSudoPasswords = class(TRefObject)
  private
    FSecrets: TSecrets;
    FNames: TArray<string>;
    FValues: TArray<string>;
    // 0 nobody has tried it, 1 right, 2 wrong
    FStates: TArray<Integer>;
    FTurn: TMutex;
    FHasTurn: string;
  public
    constructor Create(const Secrets: TSecrets);
    // SecretName is empty to ask. Raises EPuyrig if another host has refused the password. The caller has to
    // call Tried
    function Take(const SecretName, Host: string): string;
    procedure Tried(const SecretName, Host: string; IsRight: Boolean);
    // Instead of Tried, if it did not come to that
    procedure GiveUp(const Host: string);
  end;

  // What all hosts share
  TErrand = class(TRefObject)
  private
    FArchives: TArray<string>;
    FArchiveKeys: TArray<string>;
    FPacking: TMutex;
    function ArchiveFor(const Files: TArray<string>): string;
  public
    Project: TProject;
    Mode: TMode;
    // nil for the roles of the hosts
    Task: TRole;
    Transport: ITransport;
    Programs: TPrograms;
    Passwords: TSudoPasswords;
    // Only so many log in at the same time: sshd turns some away beyond ten, above all on a jump host
    LoggingIn: TSemaphore;
    constructor Create(const AProject: TProject; AMode: TMode; const ATransport: ITransport);
    destructor Destroy; override;
    // Never raises for something that is wrong with the host
    function SetUp(const Host: THost; const Print: TProc<TReport>): TResult;
  private
    function Attempt(
      const Host: THost;
      const Print: TProc<TReport>;
      out MayRetry: Boolean
    ): TResult;
  end;

implementation

uses
  Puy.Crypto,
  Puy.Resources,
  Puy.Tar,
  Puyrig.Commands,
  Puyrig.Common,
  Puyrig.Platform,
  Puyrig.Steps,
  Puyrig.Wire,
  System.Classes,
  System.IOUtils,
  System.JSON,
  System.Math,
  System.ZLib;

const
  LoginsAtOnce = 8;
  Attempts = 3;
  BlockSize = 256 * 1024;
  Prompt = 'puyrig-password:';
  // For `sh` of any system, up to the last line. It talks by lines, too: `read` takes no byte more than its
  // line from the input, and `head -c` no more than it is told. The prompt of sudo comes without an end of
  // line, and sudo-rs puts it into a text of its own
  Bootstrap = '''
    set -eu
    say() { echo "puyrig-boot $*"; }
    say system "$(uname -s)" "$(uname -m)"
    read -r hash sudo
    umask 077
    directory=${XDG_CACHE_HOME:-$HOME/.cache}/puyrig
    program=$directory/$hash
    right() { [ "$(sha256sum "$1" 2>/dev/null | cut -c1-64)" = "$hash" ]; }
    if ! right "$program"; then
      mkdir -p "$directory"
      if command -v gzip >/dev/null; then say need gzip; else say need plain; fi
      read -r form size
      if [ "$form" = gzip ]; then
        head -c "$size" | gzip -d > "$program.$$" || true
      else
        head -c "$size" > "$program.$$" || true
      fi
      right "$program.$$" || { rm -f "$program.$$"; say damaged; exit 1; }
      chmod 700 "$program.$$"
      mv "$program.$$" "$program"
    fi
    touch "$program"
    find "$directory" -type f ! -name "$hash" -mtime +1 -exec rm -f {} + 2>/dev/null || true
    "$program" version >/dev/null 2>&1 || { say cannot-run "$directory"; exit 1; }
    umask 022
    if [ "$sudo" = no ] || [ "$(id -u)" = 0 ]; then
      say start; exec "$program" agent 2>&1
    elif ! command -v sudo >/dev/null; then
      say no-sudo; exit 1
    elif sudo -k -n true 2>/dev/null; then
      say start; exec sudo -n "$program" agent 2>&1
    else
      say password; exec sudo -k -S -p PROMPT "$program" agent 2>&1
    fi
    ''';

{ TPrograms }

function TPrograms.HashOf(const Name: string): string;
begin
  var Path := 'agents/' + Name + '.sha256';
  if not TResources.Exists(Path) then
    raise EPuyrig.Create(
      'this puyrig was built without the programs for the targets, so it can only be used with --local; ' +
          'build it with build.sh'
    );
  Result := TResources.ReadAllText(Path).Trim;
end;

function TPrograms.Get(const Name: string): TBytes;
begin
  for var I := 0 to High(FNames) do
    if FNames[I] = Name then
      Exit(FPacked[I]);
  Result := TResources.ReadAllBytes('agents/' + Name + '.gz');
  FNames := FNames + [Name];
  FPacked := FPacked + [Result];
end;

{ TSudoPasswords }

constructor TSudoPasswords.Create(const Secrets: TSecrets);
begin
  FSecrets := Secrets;
  FTurn := TMutex.Create;
end;

function TSudoPasswords.Take(const SecretName, Host: string): string;
begin
  FTurn.Acquire;
  FHasTurn := Host;
  try
    // One without a name is asked for, once for all hosts
    if (SecretName = '') and not Contains(FSecrets.Names, '') then
    begin
      var Secret := Default(TSecret);
      Secret.Source := TSecretSource.Prompt;
      Secret.Place := 'Password for sudo';
      FSecrets.Add(Secret);
    end;
    Result := FSecrets.Value(SecretName, Host);
    for var I := 0 to High(FValues) do
      if FValues[I] = Result then
      begin
        if FStates[I] = 2 then
          raise EPuyrig.Create(
            'not tried: ' + FNames[I] + ' has refused the same password for sudo'
          );
        // Known to be right somewhere: no need to go one by one
        FHasTurn := '';
        FTurn.Release;
        Exit;
      end;
  except
    if FHasTurn = Host then
    begin
      FHasTurn := '';
      FTurn.Release;
    end;
    raise;
  end;
end;

procedure TSudoPasswords.Tried(const SecretName, Host: string; IsRight: Boolean);
begin
  if FHasTurn <> Host then
    Exit;
  FValues := FValues + [FSecrets.Value(SecretName, Host)];
  FNames := FNames + [Host];
  FStates := FStates + [IfThen(IsRight, 1, 2)];
  FHasTurn := '';
  FTurn.Release;
end;

procedure TSudoPasswords.GiveUp(const Host: string);
begin
  if FHasTurn <> Host then
    Exit;
  FHasTurn := '';
  FTurn.Release;
end;

{ TErrand }

constructor TErrand.Create(
  const AProject: TProject;
  AMode: TMode;
  const ATransport: ITransport
);
begin
  Project := AProject;
  Mode := AMode;
  Transport := ATransport;
  Programs := TPrograms.Create;
  Passwords := TSudoPasswords.Create(AProject.Secrets);
  LoggingIn := TSemaphore.Create(LoginsAtOnce);
  FPacking := TMutex.Create;
end;

destructor TErrand.Destroy;
begin
  for var Path in FArchives do
    if TFile.Exists(Path) then
      TFile.Delete(Path);
  inherited;
end;

function IsScript(const Path: string): Boolean;
begin
  var Stream := TFile.OpenRead(Path);
  var Start: TBytes;
  SetLength(Start, 2);
  Result := (Stream.Read(Start, 0, 2) = 2) and (Start[0] = Ord('#')) and (Start[1] = Ord('!'));
  Stream.Close;
end;

procedure AddToArchive(const Writer: TTarWriter; const Directory, Name: string);
const
  Plain: TFilePermissions = [
    TFilePermission.fpOwnerRead,
    TFilePermission.fpOwnerWrite,
    TFilePermission.fpGroupRead,
    TFilePermission.fpOtherRead
  ];
  Executable: TFilePermissions = [
    TFilePermission.fpOwnerExecute,
    TFilePermission.fpGroupExecute,
    TFilePermission.fpOtherExecute
  ];
begin
  var Path := TPath.Combine(Directory, Name);
  var Info := TFile.GetInfo(Path, False);
  var Entry := Default(TTarEntry);
  Entry.Name := Name;
  Entry.Modified := TInstant.FromUnixSeconds(Info.Modified div 1000000000);
  Entry.Permissions := Plain;
  case Info.Kind of
    TFileKind.fkFile:
    begin
      Entry.Kind := TTarEntryKind.RegularFile;
      Entry.Size := Info.Size;
      var IsProgram := False;
      if Info.HasPermissions then
        IsProgram := TFilePermission.fpOwnerExecute in Info.Permissions
      else
        // Windows has no permissions to send
        IsProgram := IsScript(Path);
      if IsProgram then
        Entry.Permissions := Plain + Executable;
      var Stream := TFile.OpenRead(Path);
      Writer.AddEntry(Entry, Stream);
      Stream.Close;
    end;
    TFileKind.fkDirectory:
    begin
      Entry.Kind := TTarEntryKind.Directory;
      Entry.Permissions := Plain + Executable;
      Writer.AddEntry(Entry);
      for var Inner in TDirectory.GetFileSystemEntries(Path) do
        AddToArchive(Writer, Directory, Name + '/' + TPath.GetFileName(Inner));
    end;
    TFileKind.fkSymLink:
    begin
      Entry.Kind := TTarEntryKind.SymLink;
      Entry.LinkTarget := TFile.GetSymLinkTarget(Path);
      Writer.AddEntry(Entry);
    end;
  else
    raise EPuyrig.Create('`' + Name + '` is not a file, a directory or a symbolic link');
  end;
end;

// The files as an archive, which hosts with the same steps share. Empty for none
function TErrand.ArchiveFor(const Files: TArray<string>): string;
begin
  if Length(Files) = 0 then
    Exit('');
  var Key := string.Join(#10, Files);
  FPacking.Acquire;
  try
    for var I := 0 to High(FArchiveKeys) do
      if FArchiveKeys[I] = Key then
        Exit(FArchives[I]);
    Result := TPath.Combine(TPath.GetTempPath, 'puyrig-' + TCryptoRandom.Token(12));
    var Stream := TFileStream.Create(Result, fmCreate or fmExclusive);
    FArchives := FArchives + [Result];
    if not OnWindows then
      TFile.SetPermissions(Result, [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerWrite]);
    var Zip := TZCompressionStream.Create(Stream, TZCompressionLevel.zcFastest, 31);
    var Writer := TTarWriter.Create(Zip);
    for var Name in Files do
      // A link that a step names stands for what it leads to
      if TFile.Exists(TPath.Combine(Project.Directory, Name)) and
          (TFile.GetInfo(TPath.Combine(Project.Directory, Name), False).Kind =
          TFileKind.fkSymLink) then
        Writer.Add(TFile.ReadAllBytes(TPath.Combine(Project.Directory, Name)), Name)
      else
        AddToArchive(Writer, Project.Directory, Name);
    Writer.Close;
    Zip.Close;
    Stream.Close;
    FArchiveKeys := FArchiveKeys + [Key];
  finally
    FPacking.Release;
  end;
end;

type
  // Reads the steps with the facts of a target, without being there
  TFarPlatform = class(TRefObject, IPlatform)
  private
    FFacts: TFacts;
  public
    constructor Create(const AFacts: TFacts);
    function Facts: TFacts;
    function FindUser(const Name: string; out Id: Int64): Boolean;
    function FindGroup(const Name: string; out Id: Int64): Boolean;
    function HomeOf(const User: string): string;
    function LockPath: string;
    function StateDirectory: string;
  end;

constructor TFarPlatform.Create(const AFacts: TFacts);
begin
  FFacts := AFacts;
end;

function TFarPlatform.Facts: TFacts;
begin
  Result := FFacts;
end;

function TFarPlatform.FindUser(const Name: string; out Id: Int64): Boolean;
begin
  raise EInvalidOperation.Create('only on the target');
end;

function TFarPlatform.FindGroup(const Name: string; out Id: Int64): Boolean;
begin
  raise EInvalidOperation.Create('only on the target');
end;

function TFarPlatform.HomeOf(const User: string): string;
begin
  raise EInvalidOperation.Create('only on the target');
end;

function TFarPlatform.LockPath: string;
begin
  raise EInvalidOperation.Create('only on the target');
end;

function TFarPlatform.StateDirectory: string;
begin
  raise EInvalidOperation.Create('only on the target');
end;

function ShellQuote(const S: string): string;
begin
  Result := '''' + S.Replace('''', '''\''''') + '''';
end;

// What to do about a connection that did not come about
function Advice(const Diagnostics, Address: string): string;
begin
  if Diagnostics.Contains('Host key verification failed') then
    Result := 'connect once with `ssh ' + Address +
        '`, to look at the key of the host and accept it'
  else if Diagnostics.Contains('Permission denied') then
    Result := 'try `ssh ' + Address + '`; if your key has a passphrase, add it with `ssh-add`'
  else
    Result := 'try `ssh ' + Address + '`';
end;

function MayBePassing(const Diagnostics: string): Boolean;
begin
  for var Text in [
    'Permission denied',
    'Host key verification failed',
    'Could not resolve',
    'Too many authentication failures',
    'Bad configuration'
  ] do
    if Diagnostics.Contains(Text) then
      Exit(False);
  Result := True;
end;

procedure SendFile(const Channel: IChannel; const Path: string);
begin
  var Stream := TFile.OpenRead(Path);
  var Buffer: TBytes;
  SetLength(Buffer, BlockSize);
  while True do
  begin
    var Count := Stream.Read(Buffer, 0, BlockSize);
    if Count = 0 then
      Break;
    Channel.Write(Buffer[0..Count - 1]);
  end;
  Stream.Close;
end;

procedure SendLine(const Channel: IChannel; const Line: string);
begin
  Channel.Write(TEncoding.UTF8.GetBytes(Line + #10));
end;

procedure SendProgram(const Channel: IChannel; const Packed_: TBytes; const Form: string);
begin
  var Data := Packed_;
  if Form <> 'gzip' then
  begin
    var Plain := TMemoryStream.Create;
    var Source := TMemoryStream.Create;
    Source.WriteBuffer(Packed_, Length(Packed_));
    Source.Position := 0;
    Plain.CopyFrom(TZDecompressionStream.Create(Source, 31), 0);
    SetLength(Data, Plain.Size);
    Plain.Position := 0;
    Plain.ReadBuffer(Data, Length(Data));
  end;
  SendLine(Channel, IfThen(Form = 'gzip', 'gzip ', 'plain ') + Length(Data).ToString);
  var Position := 0;
  while Position < Length(Data) do
  begin
    Channel.Write(Data[Position..Position + BlockSize - 1]);
    Inc(Position, BlockSize);
  end;
end;

function ProgramName(const System_, Machine: string): string;
begin
  if System_ <> 'Linux' then
    raise EPuyrig.Create(
      'so far, puyrig can only set up Debian and Ubuntu, but this is ' + System_
    );
  case Machine of
    'x86_64': Result := 'linux-x64';
    'aarch64': Result := 'linux-arm64';
  else
    raise EPuyrig.Create('puyrig can only set up x86_64 and arm64, but this is ' + Machine);
  end;
end;

function TErrand.Attempt(
  const Host: THost;
  const Print: TProc<TReport>;
  out MayRetry: Boolean
): TResult;
begin
  Result := Default(TResult);
  Result.Outcome := TOutcome.Failed;
  MayRetry := False;
  var SecretName := IfThen(Host.SudoPassword <> '', Host.SudoPassword, Project.SudoPassword);
  // Taken, but nobody knows yet whether it is right
  var IsTrying := False;
  var IsReached := False;
  var HasEnded := False;
  var IsLoggingIn := True;
  LoggingIn.Acquire;
  var Channel: IChannel := nil;
  try
    Channel := Transport.Open(
      Host.Address,
      'exec sh -c ' + ShellQuote(Bootstrap.Replace('PROMPT', Prompt))
    );
    var Wire := TWire.Create(
      function(var Buffer: TBytes): Integer
      begin
        Result := Channel.Read(Buffer);
      end
    );
    // What was not for puyrig: the reason, if things go wrong
    var Noise: TArray<string> := nil;
    var Prompts := 0;
    var ProgramFile := '';
    var Line: string;
    try
      while Wire.ReadLine(Line, IfThen(HasEnded, '', Prompt)) do
      begin
        if Line.StartsWith('puyrig-boot ') then
        begin
          var Words := Line.Split([' ']);
          IsReached := True;
          case Words[1] of
            'system':
            begin
              if IsLoggingIn then
                LoggingIn.Release;
              IsLoggingIn := False;
              ProgramFile := ProgramName(Words[2], Words[3]);
              SendLine(
                Channel,
                Programs.HashOf(ProgramFile) + IfThen(Host.WithoutSudo, ' no', ' yes')
              );
            end;
            'need': SendProgram(Channel, Programs.Get(ProgramFile), Words[2]);
            'damaged': raise EPuyrig.Create(
              'the program for the target did not arrive whole; is its disk full?'
            );
            'cannot-run':
              raise EPuyrig.Create(
                'programs in ' + Words[2] +
                    ' cannot run on the target; its file system may be mounted with ' +
                    'noexec'
              );
            'no-sudo':
              raise EPuyrig.Create(
                'there is no sudo on the target; log in as root, or write sudo = false for this host'
              );
          end;
          Continue;
        end;
        // The rest of the prompt of sudo-rs may be in front of it
        var Start := Line.IndexOf(Mark);
        if (Start < 0) and Line.Contains(Prompt) then
        begin
          Inc(Prompts);
          if Prompts = 1 then
          begin
            var Password := Passwords.Take(SecretName, Host.Name);
            IsTrying := True;
            // Nothing more before the program behind sudo speaks: sudo would take it for a second try
            SendLine(Channel, Password);
          end
          else
          begin
            Passwords.Tried(SecretName, Host.Name, False);
            IsTrying := False;
            raise EPuyrig.Create('sudo does not accept the password');
          end;
          Continue;
        end;
        if Start < 0 then
        begin
          if Line.Trim <> '' then
            Noise := Noise[Max(0, Length(Noise) - 19)..] + [PlainText(Line)];
          Continue;
        end;

        var Message := TJSONObject.ParseJSONValue(Line.Substring(Start + Length(Mark))) as
            TJSONObject;
        case Message.Pairs[0].JsonString.Value of
          'hello':
          begin
            if IsTrying then
              Passwords.Tried(SecretName, Host.Name, True);
            IsTrying := False;
            SendLine(Channel, Host.Name);
          end;
          'facts':
          begin
            var Facts := FactsFromJson(Message.Pairs[0].JsonValue as TJSONObject);
            var Target := TTarget.Create;
            Target.Platform := TFarPlatform.Create(Facts);
            Target.ProjectDirectory := Project.Directory;
            Target.Needs := TNeeds.Create;
            var Problems := TProblems.Create;
            Project.StepsFor(Host.Roles, Host.Variables, Target, Problems, Task);
            if Length(Problems.Texts) > 0 then
              raise EPuyrig.Create(string.Join(#10, Problems.Texts));
            var Values: TArray<string> := nil;
            for var Name in Target.Needs.Secrets do
              Values := Values + [Project.Secrets.Value(Name, Host.Name)];
            var Text := TEncoding.UTF8.GetBytes(Project.Pack(Host, Target.Needs, Values, Task));
            var Archive := ArchiveFor(Target.Needs.Files);
            var Order := TJSONObject.Create;
            Order.AddPair('mode', IfThen(Mode = TMode.Apply, 'apply', 'plan'));
            Order.AddPair('project', Length(Text));
            if Archive = '' then
              Order.AddPair('files', 0)
            else
              Order.AddPair('files', TFile.GetSize(Archive));
            SendLine(Channel, Order.ToJSON);
            Channel.Write(Text);
            if Archive <> '' then
              SendFile(Channel, Archive);
          end;
          'report':
          begin
            var Report := ReportFromJson(Message.Pairs[0].JsonValue as TJSONObject);
            // The target hides them, too, but does not know those for other steps
            for var I := 0 to High(Report.Details) do
              Report.Details[I] := Project.Secrets.Hide(Report.Details[I]);
            Print(Report);
          end;
          'summary':
          begin
            Result.Summary := SummaryFromJson(Message.Pairs[0].JsonValue as TJSONObject);
            HasEnded := True;
            if not Result.Summary.Failed then
              Result.Outcome := TOutcome.Done;
            Channel.CloseInput;
          end;
          'error': raise EPuyrig.Create(Message.Pairs[0].JsonValue.Value);
        end;
      end;
    except
      on E: EPuyrig do
      begin
        Result.Message := Project.Secrets.Hide(E.Message);
        HasEnded := True;
        Channel.Break_;
      end;
      // The other end is gone while something is on its way to it. The reason comes below
      on E: EInOutError do
        Channel.Break_;
    end;

    var Diagnostics: string;
    var Code := Channel.Finish(Diagnostics);
    if HasEnded then
      Exit;
    if not IsReached then
    begin
      Result.Outcome := TOutcome.Unreachable;
      Result.Message := 'cannot connect: ' +
          IfThen(Diagnostics <> '', Diagnostics, 'ssh ended with ' + Code.ToString) + #10 +
          Advice(Diagnostics, Host.Address);
      MayRetry := MayBePassing(Diagnostics);
      Exit;
    end;
    Result.Message :=
        'the connection ended before the work was done; the step that was running comes to its ' +
        'end on the target, and no more after it. Run the same command again'#10 +
        LastLines(Diagnostics + #10 + Project.Secrets.Hide(string.Join(#10, Noise)));
  finally
    if IsLoggingIn then
      LoggingIn.Release;
    if IsTrying then
      // It was not the password that went wrong, but nobody knows: the next one has to try it
      Passwords.GiveUp(Host.Name);
  end;
end;

function TErrand.SetUp(const Host: THost; const Print: TProc<TReport>): TResult;
begin
  Result := Default(TResult);
  for var Count := 1 to Attempts do
  begin
    var MayRetry := False;
    Result := Attempt(Host, Print, MayRetry);
    if not MayRetry then
      Exit;
    if Count < Attempts then
      Sleep(1000 * Count);
  end;
end;

end.
