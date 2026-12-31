// Linux as the target
unit Puyrig.Linux;

interface

uses
  Puyrig.Platform;

type
  TLinux = class(TRefObject, IPlatform)
  private
    FFacts: TFacts;
    function Lookup(const Database, Name: string; out Entry: TArray<string>): Boolean;
  public
    // Name is what the project calls this computer
    constructor Create(const Name: string);
    function Facts: TFacts;
    function FindUser(const Name: string; out Id: Int64): Boolean;
    function FindGroup(const Name: string; out Id: Int64): Boolean;
    function HomeOf(const User: string): string;
    function LockPath: string;
    function StateDirectory: string;
  end;

// Release is the contents of /etc/os-release
function ReadRelease(const Release, Arch: string): TFacts;

implementation

uses
  Puy.OS,
  Puy.Process,
  Puyrig.Common,
  System.IOUtils,
  System.SysUtils;

function ReadRelease(const Release, Arch: string): TFacts;
begin
  Result := Default(TFacts);
  Result.Os := 'linux';
  Result.Arch := Arch;
  Result.Known := True;
  var Like := '';
  for var Line in Release.Split([#10]) do
  begin
    var Split := Line.IndexOf('=');
    if Split < 1 then
      Continue;
    var Value := Line.Substring(Split + 1).Trim.Trim(['"', '''']);
    case Line.Substring(0, Split).Trim of
      'ID': Result.Distro := Value;
      'ID_LIKE': Like := Value;
      'VERSION_ID': Result.Version := Value;
      'VERSION_CODENAME': Result.Codename := Value;
    end;
  end;
  // Fedora has no ID_LIKE, and that of Amazon Linux is only `fedora`
  for var Name in (Result.Distro + ' ' + Like).Split([' ']) do
    case Name of
      'debian', 'ubuntu': Result.Family := 'debian';
      'rhel', 'fedora', 'centos': Result.Family := 'redhat';
    end;
end;

constructor TLinux.Create(const Name: string);
begin
  var Arch := '';
  case TOSVersion.Architecture of
    TOSVersion.TArchitecture.arIntelX64: Arch := 'amd64';
    TOSVersion.TArchitecture.arARM64: Arch := 'arm64';
  end;
  var Release := '';
  if TFile.Exists('/etc/os-release') then
    Release := TFile.ReadAllText('/etc/os-release');
  FFacts := ReadRelease(Release, Arch);
  FFacts.Host := Name;
end;

function TLinux.Facts: TFacts;
begin
  Result := FFacts;
end;

function TLinux.Lookup(
  const Database, Name: string;
  out Entry: TArray<string>
): Boolean;
begin
  // Also knows the users of LDAP and the like, which /etc/passwd does not
  var Found := TCommand.Create('getent')
      .Args(['--', Database, Name])
      .Stdin(TStdio.Null)
      .Output(False);
  Entry := Found.StdoutText.Trim.Split([':']);
  Result := Found.Status.Success and (Length(Entry) >= 3);
end;

function TLinux.FindUser(const Name: string; out Id: Int64): Boolean;
begin
  if TryStrToInt64(Name, Id) then
    Exit(Id >= 0);
  var Entry: TArray<string>;
  Result := Lookup('passwd', Name, Entry) and TryStrToInt64(Entry[2], Id);
end;

function TLinux.FindGroup(const Name: string; out Id: Int64): Boolean;
begin
  if TryStrToInt64(Name, Id) then
    Exit(Id >= 0);
  var Entry: TArray<string>;
  Result := Lookup('group', Name, Entry) and TryStrToInt64(Entry[2], Id);
end;

function TLinux.HomeOf(const User: string): string;
begin
  var Entry: TArray<string>;
  if not Lookup('passwd', User, Entry) or (Length(Entry) < 6) then
    raise EPuyrig.Create('there is no user `' + User + '`');
  Result := Entry[5];
end;

function TLinux.LockPath: string;
begin
  if GetCurrentUser.UserId = 0 then
    Exit('/run/puyrig.lock');
  var Directory := TPath.Combine(TPath.GetHomePath, '.cache', 'puyrig');
  TDirectory.CreateDirectory(Directory);
  Result := TPath.Combine(Directory, 'lock');
end;

function TLinux.StateDirectory: string;
begin
  if GetCurrentUser.UserId = 0 then
    Result := '/var/lib/puyrig'
  else
    Result := TPath.Combine(TPath.GetHomePath, '.local/state/puyrig');
end;

end.
