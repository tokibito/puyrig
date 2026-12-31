unit Puyrig.Common_test;

interface

implementation

uses
  Puy.Testing,
  Puyrig.Common,
  Puyrig.Diff,
  Puyrig.Files,
  Puyrig.Linux,
  System.SysUtils;

[Test]
procedure FindsWhatWasMeant;
begin
  Assert(Nearest('fiel', ['file', 'link']) = 'file');
  Assert(Nearest('ownr', ['owner', 'mode']) = 'owner');
  Assert(Nearest('Mode', ['owner', 'mode']) = 'mode');
  Assert(Nearest('source', ['owner', 'mode']) = '');
  Assert(Nearest('x', ['y']) = '');
end;

[Test]
procedure TakesControlCharactersAway;
begin
  Assert(PlainText('a'#27'[31mb'#7#10'c') = 'ab'#10'c');
end;

[Test]
procedure ShowsWhatDiffers;
begin
  Assert(DiffText('a'#10, 'a'#10) = '');
  Assert(DiffText('', 'a'#10) = '+ a');
  Assert(DiffText('a'#10'b'#10'c'#10, 'a'#10'x'#10'c'#10) = '  a'#10'- b'#10'+ x'#10'  c');
  Assert(DiffText('a'#10, 'a') = '- a'#10'+ a (no end of line)');
  Assert(
    DiffText('1'#10'2'#10'3'#10'4'#10'5'#10'6'#10, '1'#10'2'#10'3'#10'4'#10'5'#10) =
        '...'#10'  3'#10'  4'#10'  5'#10'- 6'
  );
end;

[Test]
procedure ReadsModes;
begin
  var Mode: TFilePermissions;
  for var Text in ['0644', '4755', '1777', '0000'] do
    Assert(TryParseMode(Text, Mode) and (ModeText(Mode) = Text), Text);
  Assert(TryParseMode('755', Mode) and (ModeText(Mode) = '0755'));
  for var Text in ['', '9', '64', '0o644', '00644', 'u+x'] do
    Assert(not TryParseMode(Text, Mode), Text);
end;

[Test]
procedure KnowsTheSystems;
begin
  var Facts := ReadRelease(
    'ID=ubuntu'#10'ID_LIKE=debian'#10'VERSION_ID="24.04"'#10'VERSION_CODENAME=noble'#10,
    'arm64'
  );
  Assert((Facts.Distro = 'ubuntu') and (Facts.Family = 'debian') and (Facts.Version = '24.04'));
  Assert((Facts.Codename = 'noble') and (Facts.Os = 'linux') and (Facts.Arch = 'arm64'));
  Assert(ReadRelease('ID=debian', '').Family = 'debian');
  Assert(ReadRelease('ID="rocky"'#10'ID_LIKE="rhel centos fedora"', '').Family = 'redhat');
  Assert(ReadRelease('ID=fedora', '').Family = 'redhat');
  Assert(ReadRelease('ID="amzn"'#10'ID_LIKE="fedora"', '').Family = 'redhat');
  Assert(ReadRelease('ID=alpine', '').Family = '');
end;

end.
