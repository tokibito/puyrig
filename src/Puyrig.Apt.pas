// Packages of Debian and Ubuntu: apt, deb, apt_repository and ppa
unit Puyrig.Apt;

interface

uses
  Puyrig.Fields,
  Puyrig.Steps,
  System.SysUtils;

type
  TAnswer = record
    Package: string;
    Question: string;
    Kind: string;
    Value: TNamedText;
  end;

  TAptStep = class(TStep)
  private
    FPackages: TArray<string>;
    FIsAbsent: Boolean;
    FWithRecommends: Boolean;
    FAnswers: TArray<TAnswer>;
    function Affected: TArray<string>;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
  end;

  TDebStep = class(TStep)
  private
    FPackage: string;
    FVersion: string;
    FUrl: string;
    FHash: string;
    FSource: string;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  TRepositoryStep = class(TStep)
  private
    FName: string;
    FIsAbsent: Boolean;
    // The .sources file without the line for the key
    FEntry: string;
    // Of a key in the project
    FKey: TBytes;
    // Of a key to download, with its hash. A PPA has none, as Launchpad vouches for its keys
    FKeyUrl: string;
    FKeyHash: string;
    FIsPpa: Boolean;
    function SourcesPath: string;
    function KeyPath(IsBinary: Boolean): string;
    function PresentKey: string;
    function Entry(const Key: string): TBytes;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

type
  TInstalled = record
    Name: string;
    Arch: string;
    IsInstalled: Boolean;
    Version: string;
    Provides: TArray<string>;
  end;

// The output of dpkg-query with ListFormat
function ParseInstalled(const Text: string): TArray<TInstalled>;
// Name may be virtual, or have the architecture as in `libc6:arm64`
function IsThere(const List: TArray<TInstalled>; const Name: string): Boolean;

implementation

uses
  Puy.Process,
  Puyrig.Commands,
  Puyrig.Common,
  Puyrig.Download,
  Puyrig.Files,
  System.IOUtils,
  System.JSON,
  System.RegularExpressions;

const
  ListFormat = '${Package}\t${Architecture}\t${db:Status-Status}\t${Version}\t${Provides}\n';
  PackagePattern = '^[a-z0-9][a-z0-9+.-]+(:[a-z0-9-]+)?$';
  SourcesDirectory = '/etc/apt/sources.list.d/';
  KeysDirectory = '/etc/apt/keyrings/';
  Launchpad = 'https://api.launchpad.net/devel/';
  // For the timers of the system, which use apt, too, above all after the first start
  LockSeconds = 300;
  LockWait = 3000;

{ dpkg }

function ParseInstalled(const Text: string): TArray<TInstalled>;
begin
  Result := nil;
  var Lines := Text.Split([#10]);
  SetLength(Result, Length(Lines));
  var Count := 0;
  for var Line in Lines do
  begin
    var Parts := Line.Split([#9]);
    if Length(Parts) < 5 then
      Continue;
    var Item := Default(TInstalled);
    Item.Name := Parts[0];
    Item.Arch := Parts[1];
    Item.IsInstalled := Parts[2] = 'installed';
    Item.Version := Parts[3];
    if Parts[4] <> '' then
      for var Provided in Parts[4].Split([',']) do
        // Such as `libz-dev (= 1.3)`
        Item.Provides := Item.Provides + [Provided.Trim.Split([' '])[0]];
    Result[Count] := Item;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function IsThere(const List: TArray<TInstalled>; const Name: string): Boolean;
begin
  for var Item in List do
    if Item.IsInstalled and
        ((Item.Name = Name) or (Item.Name + ':' + Item.Arch = Name) or
        Contains(Item.Provides, Name)) then
      Exit(True);
  Result := False;
end;

function Installed: TArray<TInstalled>;
begin
  Result := ParseInstalled(Ask('dpkg-query', ['-W', '-f', ListFormat]));
end;

function InstalledVersion(const Package: string): string;
begin
  Result := '';
  for var Item in Installed do
    if Item.IsInstalled and (Item.Name = Package) then
      Result := Item.Version;
end;

// Something was cut short, such as by a power failure
function IsBroken: Boolean;
begin
  var Found := Ask('dpkg', ['--audit']);
  var Waited := 0;
  // Then it tells what is half done just because another program is at work, such as the apt-get of a
  // puyrig that was cut short
  while Found.Contains('Another process has locked') do
  begin
    if Waited >= LockSeconds * 1000 then
      raise EPuyrig.Create('another program installs packages; try again when it is done');
    Sleep(LockWait);
    Inc(Waited, LockWait);
    Found := Ask('dpkg', ['--audit']);
  end;
  Result := Found.Trim <> '';
end;

{ apt-get }

function LogPath(const Target: TTarget): string;
begin
  Result := TPath.Combine(Target.Platform.StateDirectory, 'apt.log');
end;

// The output goes to a file, and Ctrl+C does not reach the program: dpkg must not stop half way, also
// when puyrig does
function RunApt(
  const Name: string;
  const Args: TArray<string>;
  const Target: TTarget;
  out Output: string
): Boolean;
begin
  var Path := LogPath(Target);
  if not TDirectory.Exists(TPath.GetDirectoryName(Path)) then
    TDirectory.CreateDirectory(TPath.GetDirectoryName(Path));
  if TFile.Exists(Path) then
    TFile.Delete(Path);
  TFile.CreateNew(Path, OwnerOnly).Close;
  var Status := TCommand.Create(Name)
      .Args(Args)
      .Env('DEBIAN_FRONTEND', 'noninteractive')
      .Env('LC_ALL', 'C.UTF-8')
      .Stdin(TStdio.Null)
      .Stdout(TStdio.FromFile(Path, True))
      .Stderr(TStdio.ToStdout)
      .NewProcessGroup
      .Status;
  Output := PlainText(TFile.ReadAllText(Path));
  Result := Status.Success;
end;

procedure Apt(const Args: TArray<string>; const Target: TTarget);
begin
  var Options: TArray<string> := [
    '-y',
    '-q',
    '-o',
    'DPkg::Lock::Timeout=' + LockSeconds.ToString,
    // Keeps the configuration files that were changed, without a question
    '-o',
    'Dpkg::Options::=--force-confdef',
    '-o',
    'Dpkg::Options::=--force-confold',
    // A repository that does not answer is a failure, not a warning
    '-o',
    'APT::Update::Error-Mode=any'
  ];
  var Waited := 0;
  while True do
  begin
    var Output: string;
    if RunApt('apt-get', Options + Args, Target, Output) then
      Exit;
    // `update` does not wait for the lock of the lists
    if (Waited < LockSeconds * 1000) and Output.Contains('Could not get lock') then
    begin
      Sleep(LockWait);
      Inc(Waited, LockWait);
      Continue;
    end;
    raise EPuyrig.Create(
      '`apt-get ' + Args[0] + '` failed; all of its output is in ' + LogPath(Target) + #10 +
          LastLines(Output)
    );
  end;
end;

procedure UpdateLists(const Target: TTarget);
begin
  Apt(['update'], Target);
  Target.ListsAreFresh := True;
end;

procedure Repair(const Target: TTarget);
begin
  var Output: string;
  // Only to wait for another apt, which lets go of the lock of dpkg from time to time
  RunApt('apt-get', ['check', '-o', 'DPkg::Lock::Timeout=' + LockSeconds.ToString], Target, Output);
  if IsBroken and
      not RunApt(
        'dpkg',
        ['--configure', '-a', '--force-confdef', '--force-confold'],
        Target,
        Output
      ) then
    raise EPuyrig.Create(
      '`dpkg --configure -a` failed; packages from before puyrig are not set up completely'#10 +
          LastLines(Output)
    );
end;

{ TAptStep }

procedure TAptStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPackages := Fields.Texts('apt');
  Title := 'apt ' + FirstLine(string.Join(' ', FPackages));
  if Length(FPackages) = 0 then
    Fields.Wrong('apt', 'name the packages, such as ["curl", "git"]');
  for var Package in FPackages do
    if (Package <> '') and not Fields.IsOpen('apt') and
        not TRegEx.IsMatch(Package, PackagePattern) then
      Fields.Wrong('apt', '`' + Package + '` is not the name of a package');
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  FWithRecommends := Fields.Flag('recommends', True);
  if FIsAbsent then
    RefuseKeys(Fields, ['debconf', 'recommends'], 'not together with state = "absent"');
  for var Item in Fields.Tables('debconf') do
  begin
    var Answer := Default(TAnswer);
    if Length(FPackages) > 0 then
      Answer.Package := FPackages[0];
    if Item.Has('package') then
      Answer.Package := Item.Needed('package');
    Answer.Question := Item.Needed('question');
    Answer.Kind := Item.Needed('type');
    if Item.Has('value') then
      Answer.Value := Item.SecretOrText('value')
    else
      Item.Needed('value');
    if (Answer.Package + Answer.Question + Answer.Kind).IndexOfAny([' ', #9, #10]) >= 0 then
      Item.Wrong('', 'the package, the question and the type have no spaces');
    Item.Finish;
    FAnswers := FAnswers + [Answer];
  end;
end;

// Those that have to come or to go
function TAptStep.Affected: TArray<string>;
begin
  Result := nil;
  var List := Installed;
  for var Package in FPackages do
    if FIsAbsent then
    begin
      // One that only provides the name was not asked for
      for var Item in List do
        if Item.IsInstalled and
            ((Item.Name = Package) or (Item.Name + ':' + Item.Arch = Package)) then
        begin
          Result := Result + [Package];
          Break;
        end;
    end
    else if not IsThere(List, Package) then
      Result := Result + [Package];
end;

function TAptStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if IsBroken then
    AddChange(Result, 'complete the packages that an interrupted dpkg has left');
  var Packages := Affected;
  if Length(Packages) > 0 then
    AddChange(Result, IfThen(FIsAbsent, 'remove ', 'install ') + string.Join(' ', Packages));
end;

procedure TAptStep.Apply(const Target: TTarget);
begin
  Repair(Target);
  var Packages := Affected;
  if Length(Packages) = 0 then
    Exit;
  if FIsAbsent then
  begin
    Apt(['remove', '--'] + Packages, Target);
    Exit;
  end;
  if not Target.ListsAreFresh then
    UpdateLists(Target);
  if Length(FAnswers) > 0 then
  begin
    // By the standard input, as it may be a password
    var Answers := '';
    for var Answer in FAnswers do
    begin
      var Value := Answer.Value.Text;
      if Answer.Value.Secret <> '' then
        Value := Target.Secrets.Value(Answer.Value.Secret);
      if Value.Contains(#10) then
        raise EPuyrig.Create('the answer to `' + Answer.Question + '` has more than one line');
      Answers := Answers +
          string.Join(' ', [Answer.Package, Answer.Question, Answer.Kind, Value]) + #10;
    end;
    // It is in a package that is not in all images of containers
    Tell('debconf-set-selections', [], Answers);
  end;
  var Args: TArray<string> := ['install'];
  if not FWithRecommends then
    Args := Args + ['--no-install-recommends'];
  Apt(Args + ['--'] + Packages, Target);
end;

{ TDebStep }

procedure TDebStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPackage := Fields.Needed('deb');
  Title := 'deb ' + FPackage;
  if (FPackage <> '') and not Fields.IsOpen('deb') and
      not TRegEx.IsMatch(FPackage, PackagePattern) then
    Fields.Wrong('deb', 'write the name of the package here, and the file as `url` or `source`');
  if Fields.Has('url') = Fields.Has('source') then
  begin
    Fields.Wrong('', 'write either `url` or `source`');
    Exit;
  end;
  if Fields.Has('source') then
  begin
    RefuseKeys(Fields, ['sha256'], 'only for `url`');
    FSource := ProjectFile(Fields, 'source', Target);
    if Fields.Has('version') then
      FVersion := Fields.Needed('version');
    Exit;
  end;
  ReadUrl(Fields, 'sha256', FUrl, FHash);
  if not Fields.Has('sha256') then
    Fields.Wrong('', '`sha256` is missing');
  FVersion := Fields.Needed('version');
end;

function TDebStep.Claim: string;
begin
  Result := 'deb ' + FPackage;
end;

function FieldOf(const Path, Field: string): string;
begin
  Result := Ask('dpkg-deb', ['--field', Path, Field]).Trim;
end;

function TDebStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  var Wanted := FVersion;
  if Wanted = '' then
    Wanted := FieldOf(Target.FileOf(FSource), 'Version');
  var Present := InstalledVersion(FPackage);
  if Present = '' then
    AddChange(Result, 'install version ' + Wanted)
    // A newer one may come from a repository that the package has added
  else if not TCommand.Create('dpkg')
      .Args(['--compare-versions', Present, 'ge', Wanted])
      .Status
      .Success then
    AddChange(Result, Format('version: %s becomes %s', [Present, Wanted]));
end;

procedure TDebStep.Apply(const Target: TTarget);
begin
  Repair(Target);
  var Path := '';
  var Downloaded := '';
  try
    if FSource <> '' then
      Path := Target.FileOf(FSource)
    else
    begin
      TDirectory.CreateDirectory(Target.Platform.StateDirectory);
      // apt takes only files whose name ends like this
      Downloaded := TemporaryNextTo(TPath.Combine(Target.Platform.StateDirectory, 'x')) + '.deb';
      Path := Downloaded;
      Fetch(FUrl, FHash, Path);
    end;
    var Found := FieldOf(Path, 'Package');
    if Found <> FPackage then
      raise EPuyrig.Create('the file has the package `' + Found + '`, not `' + FPackage + '`');
    Found := FieldOf(Path, 'Version');
    if (FVersion <> '') and (Found <> FVersion) then
      raise EPuyrig.Create('the file has version ' + Found + ', not ' + FVersion);
    // For what it depends on
    if not Target.ListsAreFresh then
      UpdateLists(Target);
    Apt(['install', '--', Path], Target);
  finally
    if (Downloaded <> '') and TFile.Exists(Downloaded) then
      TFile.Delete(Downloaded);
  end;
end;

{ TRepositoryStep }

procedure TRepositoryStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FIsPpa := Fields.Has('ppa');
  if FIsPpa then
  begin
    var Name := Fields.Needed('ppa');
    if Name.StartsWith('ppa:') then
      Name := Name.Substring(4);
    Title := 'ppa ' + Name;
    if Target.Platform.Facts.Known and (Target.Platform.Facts.Distro <> 'ubuntu') then
      Fields.Wrong(
        'ppa',
        'only for Ubuntu, but this is ' + Target.Platform.Facts.Distro +
            '; leave the step out here with when = { distro = "ubuntu" }'
      );
    var Parts := Name.Split(['/']);
    if (Length(Parts) <> 2) or
        not TRegEx.IsMatch(Name, '^[a-z0-9][a-z0-9+.-]*/[A-Za-z0-9][A-Za-z0-9+.-]*$') then
    begin
      if not Fields.IsOpen('ppa') then
        Fields.Wrong('ppa', 'write it as "OWNER/NAME"');
      Exit;
    end;
    FName := 'ppa-' + Parts[0] + '-' + Parts[1];
    FKeyUrl := Format(
      '%s~%s/+archive/ubuntu/%s?ws.op=getSigningKeyData',
      [Launchpad, Parts[0], Parts[1]]
    );
    FEntry := Format(
      'Types: deb'#10'URIs: https://ppa.launchpadcontent.net/%s/ubuntu'#10'Suites: %s'#10 +
          'Components: main'#10,
      [Name, Target.Platform.Facts.Codename]
    );
    FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
    Exit;
  end;

  FName := Fields.Needed('apt_repository');
  Title := 'apt_repository ' + FName;
  if (FName <> '') and not Fields.IsOpen('apt_repository') and
      not TRegEx.IsMatch(FName, '^[A-Za-z0-9][A-Za-z0-9_-]*$') then
    Fields.Wrong('apt_repository', 'use letters, digits, `_` and `-` for the name');
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
  begin
    RefuseKeys(
      Fields,
      ['uris', 'suites', 'components', 'architectures', 'key', 'key_url', 'key_sha256'],
      'not together with state = "absent"'
    );
    Exit;
  end;
  FEntry := 'Types: deb'#10;
  for var Key in ['uris', 'suites', 'components', 'architectures'] do
  begin
    var Values := Fields.Texts(Key);
    // A suite that ends with `/` is a directory, which has no components
    if (Length(Values) = 0) and ((Key = 'uris') or (Key = 'suites')) then
      Fields.Wrong('', '`' + Key + '` is missing');
    for var Value in Values do
      if Value.IndexOfAny([' ', #9, #10]) >= 0 then
        Fields.Wrong(Key, 'no spaces; write several values as a list');
    if Length(Values) > 0 then
      FEntry := FEntry +
          IfThen(Key = 'uris', 'URIs', Key.Substring(0, 1).ToUpper + Key.Substring(1)) +
          ': ' + string.Join(' ', Values) + #10;
  end;
  if Fields.Has('key') = Fields.Has('key_url') then
  begin
    Fields.Wrong('', 'write either `key`, a file of the project, or `key_url` with `key_sha256`');
    Exit;
  end;
  if Fields.Has('key') then
  begin
    RefuseKeys(Fields, ['key_sha256'], 'only for `key_url`');
    var Name := ProjectFile(Fields, 'key', Target);
    if Name <> '' then
      FKey := TFile.ReadAllBytes(Target.FileOf(Name));
    Exit;
  end;
  FKeyUrl := Fields.Needed('key_url');
  if not Fields.IsOpen('key_url') and not FKeyUrl.StartsWith('https://') then
    Fields.Wrong('key_url', 'use an address that starts with https://');
  FKeyHash := Fields.Needed('key_sha256').ToLower;
  if (FKeyHash <> '') and not TRegEx.IsMatch(FKeyHash, '^[0-9a-f]{64}$') then
    Fields.Wrong('key_sha256', 'a SHA-256 has 64 digits and letters from a to f');
end;

function TRepositoryStep.Claim: string;
begin
  Result := SourcesPath;
end;

function TRepositoryStep.SourcesPath: string;
begin
  Result := SourcesDirectory + FName + '.sources';
end;

// apt tells the two forms of a key by the name of the file
function TRepositoryStep.KeyPath(IsBinary: Boolean): string;
begin
  Result := KeysDirectory + FName + IfThen(IsBinary, '.gpg', '.asc');
end;

function IsBinaryKey(const Key: TBytes): Boolean;
begin
  Result := not TEncoding.Latin1.GetString(Key).TrimLeft.StartsWith('-----BEGIN PGP');
end;

function TRepositoryStep.Entry(const Key: string): TBytes;
begin
  Result := TEncoding.UTF8.GetBytes(FEntry + 'Signed-By: ' + Key + #10);
end;

// The path of the right key, or empty
function TRepositoryStep.PresentKey: string;
begin
  for var IsBinary in [False, True] do
  begin
    var Path := KeyPath(IsBinary);
    if not IsFileAt(Path) then
      Continue;
    if FIsPpa then
      Exit(Path);
    if FKeyHash <> '' then
    begin
      if HashOfFile(Path) = FKeyHash then
        Exit(Path);
    end
    else if KeyEquals(TFile.ReadAllBytes(Path), FKey) then
      Exit(Path);
  end;
  Result := '';
end;

function TRepositoryStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if FIsAbsent then
  begin
    for var Path in [SourcesPath, KeyPath(False), KeyPath(True)] do
      if IsFileAt(Path) then
        AddChange(Result, 'remove ' + Path);
    Exit;
  end;
  var Key := PresentKey;
  if Key = '' then
  begin
    AddChange(Result, 'write the key');
    Key := KeyPath((FKey <> nil) and IsBinaryKey(FKey));
  end;
  var Readable := Default(TAccess);
  Readable.HasMode := True;
  Readable.Mode := PlainFile;
  CompareFile(SourcesPath, Entry(Key), Readable, Target, Result);
end;

procedure TRepositoryStep.Apply(const Target: TTarget);
begin
  // What was there, to put it back
  var Paths: TArray<string> := [SourcesPath, KeyPath(False), KeyPath(True)];
  var Before: TArray<TBytes>;
  SetLength(Before, Length(Paths));
  for var I := 0 to High(Paths) do
    if IsFileAt(Paths[I]) then
      Before[I] := TFile.ReadAllBytes(Paths[I]);
  try
    if FIsAbsent then
    begin
      for var Path in Paths do
        if TFile.Exists(Path) then
          TFile.Delete(Path);
    end
    else
    begin
      var Path := PresentKey;
      if Path = '' then
      begin
        var Key := FKey;
        if FIsPpa then
        begin
          var Answer := TJSONObject.ParseJSONValue(FetchText(FKeyUrl));
          if not (Answer is TJSONString) or not Answer.Value.Contains('BEGIN PGP PUBLIC KEY') then
            raise EPuyrig.Create('Launchpad has no key for this PPA; is the name right?');
          Key := TEncoding.UTF8.GetBytes(Answer.Value);
        end
        else if FKeyUrl <> '' then
        begin
          var Temporary := TemporaryNextTo(TPath.Combine(Target.Platform.StateDirectory, 'x'));
          TDirectory.CreateDirectory(Target.Platform.StateDirectory);
          Fetch(FKeyUrl, FKeyHash, Temporary);
          Key := TFile.ReadAllBytes(Temporary);
          TFile.Delete(Temporary);
        end;
        Path := KeyPath(IsBinaryKey(Key));
        MakeDirectories(KeysDirectory.TrimRight(['/']));
        var Readable := Default(TAccess);
        Readable.HasMode := True;
        Readable.Mode := PlainFile;
        ReplaceFile(Path, Key, Readable, Target);
        // The other form of an older key
        for var Old in [KeyPath(False), KeyPath(True)] do
          if (Old <> Path) and TFile.Exists(Old) then
            TFile.Delete(Old);
      end;
      var Readable := Default(TAccess);
      Readable.HasMode := True;
      Readable.Mode := PlainFile;
      ReplaceFile(SourcesPath, Entry(Path), Readable, Target);
    end;
    UpdateLists(Target);
  except
    // With the files left as they are, the next run would find nothing to do, and every later use of apt
    // would fail
    for var I := 0 to High(Paths) do
      if Before[I] <> nil then
        ReplaceFile(Paths[I], Before[I], Default(TAccess), Target)
      else if TFile.Exists(Paths[I]) then
        TFile.Delete(Paths[I]);
    raise;
  end;
end;

end.
