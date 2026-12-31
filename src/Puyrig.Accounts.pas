// Users and groups
unit Puyrig.Accounts;

interface

uses
  Puyrig.Fields,
  Puyrig.Steps;

type
  TUserStep = class(TStep)
  private
    FName: string;
    FIsAbsent: Boolean;
    FIsSystem: Boolean;
    FHome: string;
    FShell: string;
    FGroups: TArray<string>;
    FKeys: TArray<string>;
    function MissingGroups: TArray<string>;
    function MissingKeys(const Home: string): TArray<string>;
    procedure AddKeys(const Home: string; const Target: TTarget);
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  TGroupStep = class(TStep)
  private
    FName: string;
    FIsAbsent: Boolean;
    FIsSystem: Boolean;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

implementation

uses
  Puyrig.Commands,
  Puyrig.Common,
  Puyrig.Files,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils;

const
  // What useradd of Debian takes
  NamePattern = '^[a-z_][a-z0-9_-]*\$?$';
  KeyPattern = '^(ssh-|ecdsa-|sk-)[a-z0-9@.-]+ [A-Za-z0-9+/=]+( .*)?$';

type
  TEntry = record
    Exists: Boolean;
    Home: string;
    Shell: string;
    UserId: string;
    GroupId: string;
  end;

function FindEntry(const Name: string): TEntry;
begin
  Result := Default(TEntry);
  var Parts := TryAsk('getent', ['--', 'passwd', Name]).Trim.Split([':']);
  if Length(Parts) < 7 then
    Exit;
  Result.Exists := True;
  Result.UserId := Parts[2];
  Result.GroupId := Parts[3];
  Result.Home := Parts[5];
  Result.Shell := Parts[6];
end;

function GroupExists(const Name: string): Boolean;
begin
  Result := TryAsk('getent', ['--', 'group', Name]) <> '';
end;

function ReadName(const Fields: TFields; const Key: string): string;
begin
  Result := Fields.Needed(Key);
  if (Result <> '') and not Fields.IsOpen(Key) and not TRegEx.IsMatch(Result, NamePattern) then
    Fields.Wrong(Key, '`' + Result + '` cannot be a name; use small letters, digits, `_` and `-`');
end;

procedure TUserStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FName := ReadName(Fields, 'user');
  Title := 'user ' + FName;
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
  begin
    RefuseKeys(
      Fields,
      ['groups', 'authorized_keys', 'home', 'shell', 'system'],
      'not together with state = "absent"'
    );
    if FName = 'root' then
      Fields.Wrong('user', 'puyrig does not remove root');
    Exit;
  end;
  FIsSystem := Fields.Flag('system');
  if Fields.Has('home') then
    FHome := Fields.PathText('home');
  if Fields.Has('shell') then
    FShell := Fields.PathText('shell');
  FGroups := Fields.Texts('groups');
  for var Text in Fields.Texts('authorized_keys') do
  begin
    if Text = '' then
      Continue;
    var Lines: TArray<string> := [Text];
    if not TRegEx.IsMatch(Text, KeyPattern) then
    begin
      if Fields.IsOpen('authorized_keys') then
        Continue;
      if TPath.IsPathRooted(Text) or Contains(Text.Split(['/']), '..') or
          not TFile.Exists(Target.FileOf(Text)) then
      begin
        Fields.Wrong(
          'authorized_keys',
          '`' + Text + '` is neither a public key nor a file of the project'
        );
        Continue;
      end;
      Fields.Scope.Needs.AddFile(Text);
      Lines := TFile.ReadAllLines(Target.FileOf(Text));
    end;
    for var Line in Lines do
    begin
      if (Line.Trim = '') or Line.TrimLeft.StartsWith('#') then
        Continue;
      if not TRegEx.IsMatch(Line.Trim, KeyPattern) then
        // Not the line itself: it may be a private key
        Fields.Wrong('authorized_keys', '`' + Text + '` has a line that is not a public key')
      else
        FKeys := FKeys + [Line.Trim];
    end;
  end;
end;

function TUserStep.Claim: string;
begin
  Result := 'user ' + FName;
end;

function TUserStep.MissingGroups: TArray<string>;
begin
  Result := nil;
  var Present := TryAsk('id', ['-nG', '--', FName]).Trim.Split([' ']);
  for var Group in FGroups do
    if not Contains(Present, Group) then
      Result := Result + [Group];
end;

function KeyFile(const Home: string): string;
begin
  Result := Home + '/.ssh/authorized_keys';
end;

// The comment at the end is not part of a key
function KeyOf(const Line: string): string;
begin
  var Match := TRegEx.Match(Line, '(ssh-|ecdsa-|sk-)[a-z0-9@.-]+ [A-Za-z0-9+/=]+');
  Result := IfThen(Match.Success, Match.Value);
end;

function TUserStep.MissingKeys(const Home: string): TArray<string>;
begin
  Result := nil;
  if Length(FKeys) = 0 then
    Exit;
  // The directory belongs to the user, who could lead root elsewhere by a link
  if WhatIsAt(Home + '/.ssh') = TWhat.ALink then
    raise EPuyrig.Create('`' + Home + '/.ssh` is a symbolic link; puyrig does not follow it');
  var Present: TArray<string> := nil;
  if IsFileAt(KeyFile(Home)) then
    for var Line in TFile.ReadAllLines(KeyFile(Home)) do
      if not Line.TrimLeft.StartsWith('#') then
        Present := Present + [KeyOf(Line)];
  for var Key in FKeys do
    if not Contains(Present, KeyOf(Key)) then
      Result := Result + [Key];
end;

function Comment(const Key: string): string;
begin
  var Parts := Key.Split([' ']);
  Result := IfThen(Length(Parts) > 2, string.Join(' ', Parts[2..]), KeyOf(Key)[1..30] + '...');
end;

function TUserStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  var Entry := FindEntry(FName);
  if FIsAbsent then
  begin
    if Entry.Exists then
      AddChange(Result, 'remove the user; ' + Entry.Home + ' stays');
    Exit;
  end;
  if not Entry.Exists then
  begin
    AddChange(Result, 'create the user');
    if Length(FGroups) > 0 then
      AddChange(Result, 'groups: add ' + string.Join(' ', FGroups));
    if Length(FKeys) > 0 then
      AddChange(Result, Format('add %d SSH keys', [Length(FKeys)]));
    Exit;
  end;
  if (FHome <> '') and (Entry.Home <> FHome) then
    raise EPuyrig.Create(
      'the user exists, with the home directory ' + Entry.Home + '; puyrig does not move it'
    );
  if (FShell <> '') and (Entry.Shell <> FShell) then
    AddChange(Result, Format('shell: %s becomes %s', [Entry.Shell, FShell]));
  var Groups := MissingGroups;
  if Length(Groups) > 0 then
    AddChange(Result, 'groups: add ' + string.Join(' ', Groups));
  for var Key in MissingKeys(Entry.Home) do
    AddChange(Result, 'add the SSH key ' + Comment(Key));
end;

procedure TUserStep.AddKeys(const Home: string; const Target: TTarget);
begin
  var Keys := MissingKeys(Home);
  if Length(Keys) = 0 then
    Exit;
  var Entry := FindEntry(FName);
  var Access := Default(TAccess);
  Access.Owner := Entry.UserId;
  Access.Group := Entry.GroupId;
  Access.HasMode := True;
  Access.Mode := OwnerOnly + [TFilePermission.fpOwnerExecute];
  if not TDirectory.Exists(Home) then
    raise EPuyrig.Create('there is no home directory `' + Home + '` for the SSH keys');
  if not TDirectory.Exists(Home + '/.ssh') then
  begin
    TDirectory.CreateNew(Home + '/.ssh', Access.Mode);
    SetAccess(Home + '/.ssh', Access, Target);
  end;
  var Text := '';
  if IsFileAt(KeyFile(Home)) then
    Text := TFile.ReadAllText(KeyFile(Home))
  else
    Access.Mode := OwnerOnly;
  if TFile.Exists(KeyFile(Home)) then
    Access := Default(TAccess);
  if (Text <> '') and not Text.EndsWith(#10) then
    Text := Text + #10;
  ReplaceFile(
    KeyFile(Home),
    TEncoding.UTF8.GetBytes(Text + string.Join(#10, Keys) + #10),
    Access,
    Target
  );
end;

procedure TUserStep.Apply(const Target: TTarget);
begin
  var Entry := FindEntry(FName);
  if FIsAbsent then
  begin
    Tell('userdel', ['--', FName]);
    Exit;
  end;
  for var Group in FGroups do
    if not GroupExists(Group) then
      raise EPuyrig.Create(
        'there is no group `' + Group +
            '`; make it with a step with `group`, or install its package first'
      );
  if not Entry.Exists then
  begin
    var Args: TArray<string> := [
      '--create-home',
      '--shell',
      IfThen(FShell <> '', FShell, '/bin/bash')
    ];
    if FIsSystem then
      Args := Args + ['--system'];
    if FHome <> '' then
      Args := Args + ['--home-dir', FHome];
    // The user may have the name of a group that is there already
    if GroupExists(FName) then
      Args := Args + ['--gid', FName];
    Tell('useradd', Args + ['--', FName]);
    Entry := FindEntry(FName);
  end
  else if (FShell <> '') and (Entry.Shell <> FShell) then
    Tell('usermod', ['--shell', FShell, '--', FName]);
  var Groups := MissingGroups;
  if Length(Groups) > 0 then
    Tell('usermod', ['--append', '--groups', string.Join(',', Groups), '--', FName]);
  AddKeys(Entry.Home, Target);
end;

procedure TGroupStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FName := ReadName(Fields, 'group');
  Title := 'group ' + FName;
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
    RefuseKeys(Fields, ['system'], 'not together with state = "absent"')
  else
    FIsSystem := Fields.Flag('system');
end;

function TGroupStep.Claim: string;
begin
  Result := 'group ' + FName;
end;

function TGroupStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if GroupExists(FName) = FIsAbsent then
    AddChange(Result, IfThen(FIsAbsent, 'remove the group', 'create the group'));
end;

procedure TGroupStep.Apply(const Target: TTarget);
begin
  if FIsAbsent then
    Tell('groupdel', ['--', FName])
  else if FIsSystem then
    Tell('groupadd', ['--system', '--', FName])
  else
    Tell('groupadd', ['--', FName]);
end;

end.
