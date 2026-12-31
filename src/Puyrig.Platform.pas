// What differs between the systems that puyrig sets up. Puyrig.Linux has the one there is so far
unit Puyrig.Platform;

interface

type
  // What a configuration may ask about the target
  TFacts = record
    // linux, macos or windows
    Os: string;
    // debian or redhat, with all that come from them. Empty for others
    Family: string;
    // As in /etc/os-release: ubuntu, 24.04, noble
    Distro: string;
    Version: string;
    Codename: string;
    // As Debian calls them: amd64 or arm64
    Arch: string;
    // As the project calls it, or the name of the computer for --local
    Host: string;
    // False while a configuration is checked without a target
    Known: Boolean;
  end;

  IPlatform = interface
    function Facts: TFacts;
    // False when there is no such user or group. Name may be a number
    function FindUser(const Name: string; out Id: Int64): Boolean;
    function FindGroup(const Name: string; out Id: Int64): Boolean;
    function HomeOf(const User: string): string;
    // Only one puyrig at a time may change this computer
    function LockPath: string;
    // The directory for what puyrig keeps on the target
    function StateDirectory: string;
  end;

const
  FactNames: TArray<string> = [
    'os',
    'family',
    'distro',
    'distro_version',
    'codename',
    'arch',
    'host'
  ];
  Architectures: TArray<string> = ['amd64', 'arm64'];

// Name is one of FactNames
function FactOf(const Facts: TFacts; const Name: string): string;

// To check a configuration without a target. Likely values, as they show in no message
function UnknownFacts: TFacts;

implementation

function FactOf(const Facts: TFacts; const Name: string): string;
begin
  case Name of
    'os': Result := Facts.Os;
    'family': Result := Facts.Family;
    'distro': Result := Facts.Distro;
    'distro_version': Result := Facts.Version;
    'codename': Result := Facts.Codename;
    'arch': Result := Facts.Arch;
    'host': Result := Facts.Host;
  else
    raise EArgumentException.Create(Name);
  end;
end;

function UnknownFacts: TFacts;
begin
  Result := Default(TFacts);
  Result.Os := 'linux';
  Result.Family := 'debian';
  Result.Distro := 'ubuntu';
  Result.Version := '24.04';
  Result.Codename := 'noble';
  Result.Arch := 'amd64';
  Result.Host := 'localhost';
end;

end.
