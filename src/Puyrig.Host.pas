// Chooses the platform of this computer as a target
unit Puyrig.Host;

interface

uses
  Puyrig.Platform;

// Name is what the project calls this computer. Raises for a system that puyrig cannot set up
function LocalPlatform(const Name: string): IPlatform;

implementation

uses
  Puyrig.Common,
  Puyrig.Linux,
  System.SysUtils;

function LocalPlatform(const Name: string): IPlatform;
begin
  if TOSVersion.Platform <> TOSVersion.TPlatform.pfLinux then
    raise EPuyrig.Create('so far, puyrig can only set up Debian and Ubuntu');
  Result := TLinux.Create(Name);
  if Result.Facts.Family <> 'debian' then
    raise EPuyrig.Create(
      'so far, puyrig can only set up Debian and Ubuntu, but this is `' + Result.Facts.Distro + '`'
    );
  if Result.Facts.Arch = '' then
    raise EPuyrig.Create('puyrig can only set up x86_64 and arm64');
end;

end.
