// The files of a project: puyrig.toml, puyrig.local.toml and roles/NAME.toml
unit Puyrig.Project;

interface

uses
  Puy.Toml,
  Puyrig.Fields,
  Puyrig.Platform,
  Puyrig.Secrets,
  Puyrig.Steps;

const
  MainFile = 'puyrig.toml';
  LocalFile = 'puyrig.local.toml';

type
  // A step as it is written
  TRawStep = record
    Source: TSource;
    Index: Integer;
  end;

  TRole = class(TRefObject)
  public
    Name: string;
    Variables: TTomlTable;
    Steps: TArray<TRawStep>;
  end;

  THost = class(TRefObject)
  public
    Name: string;
    // What to give to ssh
    Address: string;
    Roles: TArray<string>;
    Tags: TArray<string>;
    Variables: TTomlTable;
  end;

  TProject = class(TRefObject)
  private
    FVariables: TTomlTable;
    FSteps: TArray<TRawStep>;
    FRoles: TArray<TRole>;
    FHosts: TArray<THost>;
    FProblems: TProblems;
    FSecrets: TSecrets;
    FDirectory: string;
    function LoadSource(const Name: string): TSource;
    function ReadVariables(const Source: TSource; const Path: TArray<string>): TTomlTable;
    function ReadSteps(const Source: TSource): TArray<TRawStep>;
    procedure ReadHosts(const Source: TSource; MayAdd: Boolean);
    procedure RefuseOthers(const Source: TSource; const Allowed: TArray<string>);
    procedure ReadSecrets(const Source: TSource);
    procedure ReadMain;
    procedure ReadLocal;
    procedure ReadRoles;
    procedure CheckAll;
    procedure AddSteps(
      var Steps: TArray<TStep>;
      const Raw: TRawStep;
      const Scope: TScope;
      const Target: TTarget;
      const Problems: TProblems
    );
  public
    // Reads and checks everything. What is wrong is in Problems afterwards
    constructor Create(const Directory: string);
    function FindRole(const Name: string): TRole;
    // Sets a variable for all hosts, above all other values of it. False when there is none of that name
    function SetVariable(const Name, Value: string): Boolean;
    // The steps for a target: those of the project, and then those of the roles. What is wrong on this
    // target only goes to TargetProblems
    function StepsFor(
      const RoleNames: TArray<string>;
      const HostVariables: TTomlTable;
      const Target: TTarget;
      const TargetProblems: TProblems
    ): TArray<TStep>;
    property Problems: TProblems read FProblems;
    property Roles: TArray<TRole> read FRoles;
    property Hosts: TArray<THost> read FHosts;
    property Steps: TArray<TRawStep> read FSteps;
    property Directory: string read FDirectory;
    property Secrets: TSecrets read FSecrets;
  private
    FGiven: TTomlTable;
  end;

implementation

uses
  Puyrig.Accounts,
  Puyrig.Apt,
  Puyrig.Commands,
  Puyrig.Common,
  Puyrig.Download,
  Puyrig.Files,
  Puyrig.Regional,
  Puyrig.Services,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils;

const
  Kinds: TArray<string> = [
    'file',
    'block',
    'directory',
    'link',
    'download',
    'apt',
    'deb',
    'apt_repository',
    'ppa',
    'service',
    'user',
    'group',
    'timezone',
    'locale',
    'command',
    'shell'
  ];
  RolesDirectory = 'roles';

type
  // Stands in for the target while there is none
  TNoPlatform = class(TRefObject, IPlatform)
    function Facts: TFacts;
    function FindUser(const Name: string; out Id: Int64): Boolean;
    function FindGroup(const Name: string; out Id: Int64): Boolean;
    function HomeOf(const User: string): string;
    function LockPath: string;
    function StateDirectory: string;
  end;

function TNoPlatform.Facts: TFacts;
begin
  Result := UnknownFacts;
end;

function TNoPlatform.FindUser(const Name: string; out Id: Int64): Boolean;
begin
  Id := -1;
  Result := False;
end;

function TNoPlatform.FindGroup(const Name: string; out Id: Int64): Boolean;
begin
  Id := -1;
  Result := False;
end;

function TNoPlatform.HomeOf(const User: string): string;
begin
  Result := '/';
end;

function TNoPlatform.LockPath: string;
begin
  raise EInvalidOperation.Create('there is no target');
end;

function TNoPlatform.StateDirectory: string;
begin
  raise EInvalidOperation.Create('there is no target');
end;

function NewStep(const Kind: string): TStep;
begin
  case Kind of
    'file': Result := TFileStep.Create;
    'block': Result := TBlockStep.Create;
    'directory': Result := TDirectoryStep.Create;
    'link': Result := TLinkStep.Create;
    'download': Result := TDownloadStep.Create;
    'apt': Result := TAptStep.Create;
    'deb': Result := TDebStep.Create;
    'apt_repository', 'ppa': Result := TRepositoryStep.Create;
    'service': Result := TServiceStep.Create;
    'user': Result := TUserStep.Create;
    'group': Result := TGroupStep.Create;
    'timezone': Result := TTimezoneStep.Create;
    'locale': Result := TLocaleStep.Create;
    'command', 'shell': Result := TCommandStep.Create;
  else
    raise EArgumentException.Create(Kind);
  end;
end;

constructor TProject.Create(const Directory: string);
begin
  FDirectory := TPath.GetFullPath(Directory);
  FProblems := TProblems.Create;
  FSecrets := TSecrets.Create(FDirectory);
  FVariables := TTomlTable.Create;
  FGiven := TTomlTable.Create;
  if not TFile.Exists(TPath.Combine(FDirectory, MainFile)) then
    raise EPuyrig.Create(
      'there is no ' + MainFile + ' in ' + FDirectory + '; change to the directory of the project'
    );
  ReadMain;
  ReadLocal;
  ReadRoles;
  CheckAll;
end;

// nil after a mistake in the syntax
function TProject.LoadSource(const Name: string): TSource;
begin
  Result := nil;
  try
    Result := TSource.Create(Name, TFile.ReadAllText(TPath.Combine(FDirectory, Name)));
  except
    on E: ETomlParseError do
      FProblems.Add(
        Name,
        E.Line,
        TRegEx.Replace(E.Message, ' at line \d+, column \d+$', '')
      );
  end;
end;

procedure TProject.RefuseOthers(const Source: TSource; const Allowed: TArray<string>);
begin
  var Fields := TFields.Create(Source.Root, Source, [], TScope.Create(UnknownFacts), FProblems);
  for var Key in Allowed do
    Fields.Has(Key);
  Fields.Finish;
end;

function TableAt(const Source: TSource; const Path: TArray<string>): TTomlValue;
begin
  Result := Source.Root;
  for var Key in Path do
    if Result.Kind = TTomlKind.tkArray then
      Result := Result.AsArray[Key.ToInteger]
    else if (Result.Kind <> TTomlKind.tkTable) or not Result.AsTable.TryGetValue(Key, Result) then
      Exit(nil);
end;

// Takes Path for the table of variables, and leaves out the wrong ones
function TProject.ReadVariables(
  const Source: TSource;
  const Path: TArray<string>
): TTomlTable;
begin
  Result := TTomlTable.Create;
  var Value := TableAt(Source, Path);
  if Value = nil then
    Exit;
  if Value.Kind <> TTomlKind.tkTable then
  begin
    FProblems.Add(
      Source.Name,
      Source.Lines.Find(Path),
      'expected a table such as { NAME = "text" }'
    );
    Exit;
  end;
  for var Pair in Value.AsTable do
  begin
    var Line := Source.Lines.Find(Path + [Pair.Key]);
    if not IsVariableName(Pair.Key) then
    begin
      FProblems.Add(
        Source.Name,
        Line,
        '`' + Pair.Key +
            '` cannot be the name of a variable; use letters, digits and `_`, and none of ' +
            string.Join(', ', FactNames + ['item', 'host'])
      );
      Continue;
    end;
    try
      var UsesFacts := False;
      var Text := TScope.Create(UnknownFacts).TextOf(Pair.Value, UsesFacts);
      if (Pair.Value.Kind = TTomlKind.tkString) and (Text <> Pair.Value.AsString) then
        raise EPuyrig.Create('a variable cannot be made of others');
    except
      on E: EPuyrig do
      begin
        var Reason := E.Message;
        if Reason.StartsWith('there is no variable') then
          Reason := 'a variable cannot be made of others';
        FProblems.Add(Source.Name, Line, '`' + Pair.Key + '`: ' + Reason);
      end;
    end;
    Result[Pair.Key] := Pair.Value;
  end;
end;

function TProject.ReadSteps(const Source: TSource): TArray<TRawStep>;
begin
  Result := nil;
  var Value: TTomlValue;
  if not Source.Root.TryGetValue('step', Value) then
    Exit;
  if Value.Kind = TTomlKind.tkArray then
  begin
    var IsRight := True;
    for var Item in Value.AsArray do
      if Item.Kind <> TTomlKind.tkTable then
        IsRight := False;
    if IsRight then
    begin
      for var I := 0 to Value.AsArray.Count - 1 do
      begin
        var Raw := Default(TRawStep);
        Raw.Source := Source;
        Raw.Index := I;
        Result := Result + [Raw];
      end;
      Exit;
    end;
  end;
  FProblems.Add(Source.Name, Source.Lines.Find(['step']), 'write each step below a line [[step]]');
end;

procedure TProject.ReadHosts(const Source: TSource; MayAdd: Boolean);
begin
  var Value: TTomlValue;
  if not Source.Root.TryGetValue('hosts', Value) then
    Exit;
  if Value.Kind <> TTomlKind.tkTable then
  begin
    FProblems.Add(Source.Name, Source.Lines.Find(['hosts']), 'write a host as [hosts.NAME]');
    Exit;
  end;
  for var Pair in Value.AsTable do
  begin
    var Path: TArray<string> := ['hosts', Pair.Key];
    var Line := Source.Lines.Find(Path);
    if Pair.Value.Kind <> TTomlKind.tkTable then
    begin
      FProblems.Add(Source.Name, Line, 'write a host as [hosts.NAME]');
      Continue;
    end;
    // It becomes an argument of ssh, which must not take it for an option
    if not TRegEx.IsMatch(Pair.Key, '^[A-Za-z0-9_][A-Za-z0-9_.-]*$') then
      FProblems.Add(
        Source.Name,
        Line,
        '`' + Pair.Key + '` cannot be the name of a host; use letters, digits, `.`, `_` and `-`'
      );
    var Host: THost := nil;
    for var Known in FHosts do
      if Known.Name = Pair.Key then
        Host := Known;
    if Host = nil then
    begin
      if not MayAdd then
        Continue;
      Host := THost.Create;
      Host.Name := Pair.Key;
      Host.Address := Pair.Key;
      Host.Variables := TTomlTable.Create;
      FHosts := FHosts + [Host];
    end;
    var Fields := TFields.Create(
      Pair.Value.AsTable,
      Source,
      Path,
      TScope.Create(UnknownFacts),
      FProblems
    );
    if Fields.Has('ssh') then
    begin
      Host.Address := Fields.Needed('ssh');
      if Host.Address.StartsWith('-') then
        Fields.Wrong('ssh', 'it cannot start with `-`');
    end;
    if Fields.Has('tags') then
      Host.Tags := Fields.Texts('tags');
    if Fields.Has('vars') then
      for var Variable in ReadVariables(Source, Path + ['vars']) do
        Host.Variables[Variable.Key] := Variable.Value;
    if Fields.Has('roles') then
    begin
      Host.Roles := Fields.Texts('roles');
      for var Role in Host.Roles do
        if not TFile.Exists(TPath.Combine(FDirectory, RolesDirectory, Role + '.toml')) then
          Fields.Wrong(
            'roles',
            'there is no role `' + Role + '`: ' + RolesDirectory + '/' + Role + '.toml is missing'
          );
    end;
    Fields.Finish;
  end;
end;

procedure TProject.ReadSecrets(const Source: TSource);
begin
  var Value: TTomlValue;
  if not Source.Root.TryGetValue('secrets', Value) then
    Exit;
  if Value.Kind <> TTomlKind.tkTable then
  begin
    FProblems.Add(Source.Name, Source.Lines.Find(['secrets']), 'write the secrets below [secrets]');
    Exit;
  end;
  for var Pair in Value.AsTable do
  begin
    var Path: TArray<string> := ['secrets', Pair.Key];
    if Pair.Value.Kind <> TTomlKind.tkTable then
    begin
      FProblems.Add(
        Source.Name,
        Source.Lines.Find(Path),
        '`' + Pair.Key +
            '`: say where the secret comes from, such as { env = "NAME" }; it has no place in ' +
            'this file itself'
      );
      Continue;
    end;
    var Fields := TFields.Create(
      Pair.Value.AsTable,
      Source,
      Path,
      TScope.Create(UnknownFacts),
      FProblems
    );
    var Secret := Default(TSecret);
    Secret.Name := Pair.Key;
    var Count := 0;
    for var Key in ['env', 'file', 'command'] do
      if Fields.Has(Key) then
        Inc(Count);
    if Count <> 1 then
      Fields.Wrong('', '`' + Pair.Key + '`: write one of `env`, `file` and `command`')
    else if Fields.Has('env') then
    begin
      Secret.Source := TSecretSource.Environment;
      Secret.Place := Fields.Needed('env');
    end
    else if Fields.Has('file') then
    begin
      Secret.Source := TSecretSource.File_;
      Secret.Place := Fields.Needed('file');
    end
    else
    begin
      Secret.Source := TSecretSource.Command;
      Secret.Arguments := Fields.Texts('command');
      if (Length(Secret.Arguments) = 0) or (Secret.Arguments[0] = '') then
        Fields.Wrong('command', 'write the program and its arguments, such as ["pass", "NAME"]');
    end;
    Fields.Finish;
    FSecrets.Add(Secret);
  end;
end;

procedure TProject.ReadMain;
begin
  var Source := LoadSource(MainFile);
  if Source = nil then
    Exit;
  RefuseOthers(Source, ['vars', 'hosts', 'secrets', 'step']);
  FVariables := ReadVariables(Source, ['vars']);
  FSteps := ReadSteps(Source);
  ReadSecrets(Source);
  ReadHosts(Source, True);
end;

procedure TProject.ReadLocal;
begin
  if not TFile.Exists(TPath.Combine(FDirectory, LocalFile)) then
    Exit;
  var Source := LoadSource(LocalFile);
  if Source = nil then
    Exit;
  RefuseOthers(Source, ['vars', 'hosts', 'secrets']);
  ReadSecrets(Source);
  for var Pair in ReadVariables(Source, ['vars']) do
    FVariables[Pair.Key] := Pair.Value;
  ReadHosts(Source, True);
end;

procedure TProject.ReadRoles;
begin
  var Parent := TPath.Combine(FDirectory, RolesDirectory);
  if not TDirectory.Exists(Parent) then
    Exit;
  for var Path in TDirectory.GetFiles(Parent, '*.toml') do
  begin
    var Role := TRole.Create;
    Role.Name := TPath.GetFileNameWithoutExtension(Path);
    Role.Variables := TTomlTable.Create;
    FRoles := FRoles + [Role];
    var Source := LoadSource(RolesDirectory + '/' + TPath.GetFileName(Path));
    if Source = nil then
      Continue;
    RefuseOthers(Source, ['vars', 'step']);
    Role.Variables := ReadVariables(Source, ['vars']);
    Role.Steps := ReadSteps(Source);
  end;
end;

function TProject.FindRole(const Name: string): TRole;
begin
  Result := nil;
  for var Role in FRoles do
    if Role.Name = Name then
      Result := Role;
end;

function TProject.SetVariable(const Name, Value: string): Boolean;
begin
  Result := FVariables.ContainsKey(Name);
  for var Role in FRoles do
    Result := Result or Role.Variables.ContainsKey(Name);
  for var Host in FHosts do
    Result := Result or Host.Variables.ContainsKey(Name);
  if Result then
    FGiven[Name] := TTomlString.Create(Value);
end;

function Applies(const Fields: TFields; const Facts: TFacts): Boolean;
begin
  Result := True;
  var Value := Fields.Raw('when');
  if Value = nil then
    Exit;
  if Value.Kind <> TTomlKind.tkTable then
  begin
    Fields.Wrong('when', 'expected a table such as { distro = "ubuntu" }');
    Exit;
  end;
  for var Pair in Value.AsTable do
    try
      var UsesFacts := False;
      var Actual := Fields.Scope.Expand('{{' + Pair.Key + '}}', UsesFacts);
      if Actual = '{{' + Pair.Key + '}}' then
        raise EPuyrig.Create('`' + Pair.Key + '` is not the name of a variable');
      var Wanted: TArray<string> := nil;
      if Pair.Value.Kind = TTomlKind.tkArray then
        for var Item in Pair.Value.AsArray do
          Wanted := Wanted + [Fields.Scope.TextOf(Item, UsesFacts)]
      else
        Wanted := [Fields.Scope.TextOf(Pair.Value, UsesFacts)];
      if not Contains(Wanted, Actual) then
        Result := False;
    except
      on E: EPuyrig do
        Fields.Wrong('when', E.Message);
    end;
  // Without a target every step is checked
  if not Facts.Known then
    Result := True;
end;

procedure TProject.AddSteps(
  var Steps: TArray<TStep>;
  const Raw: TRawStep;
  const Scope: TScope;
  const Target: TTarget;
  const Problems: TProblems
);
begin
  var Path: TArray<string> := ['step', Raw.Index.ToString];
  var Table := Raw.Source.Root['step'].AsArray[Raw.Index].AsTable;
  var Line := Raw.Source.Lines.Find(Path);

  var Kind := '';
  for var Name in Kinds do
    // For the steps of files, `group` is who may use them
    if Table.ContainsKey(Name) and ((Name <> 'group') or (Kind = '')) then
    begin
      if Kind <> '' then
      begin
        Problems.Add(
          Raw.Source.Name,
          Line,
          'a step does one thing, but this has `' + Kind + '` and `' + Name + '`; make two of it'
        );
        Exit;
      end;
      Kind := Name;
    end;
  if Kind = '' then
  begin
    var Message := 'a step needs one of ' + string.Join(', ', Kinds);
    for var Pair in Table do
    begin
      var Near := Nearest(Pair.Key, Kinds);
      if Near <> '' then
        Message := 'there is no step `' + Pair.Key + '`; did you mean `' + Near + '`?';
    end;
    Problems.Add(Raw.Source.Name, Line, Message);
    Exit;
  end;

  var StepScope := Scope;
  if Table.ContainsKey('vars') then
    StepScope := Scope.With_(ReadVariables(Raw.Source, Path + ['vars']));
  var Values: TArray<TTomlValue> := [nil];
  if Table.ContainsKey('each') then
  begin
    if Table['each'].Kind <> TTomlKind.tkArray then
    begin
      Problems.Add(
        Raw.Source.Name,
        Raw.Source.Lines.Find(Path + ['each']),
        '`each`: expected a list such as ["a", "b"]'
      );
      Exit;
    end;
    Values := nil;
    for var Value in Table['each'].AsArray do
      Values := Values + [Value];
  end;
  for var Value in Values do
  begin
    var ItemScope := StepScope;
    if Value <> nil then
    begin
      ItemScope := StepScope.With_(nil);
      ItemScope.Item := Value;
    end;
    var Fields := TFields.Create(Table, Raw.Source, Path, ItemScope, Problems);
    Fields.Has('vars');
    Fields.Has('each');
    if not Applies(Fields, Target.Platform.Facts) then
      Continue;
    var Step := NewStep(Kind);
    Step.FileName := Raw.Source.Name;
    Step.Line := Line;
    Step.IsConditional := Table.ContainsKey('when');
    Step.Read(Fields, Target);
    Fields.Finish;
    for var Other in Steps do
      if (Step.Fights(Other) or Other.Fights(Step)) and
          (Target.Platform.Facts.Known or not (Step.IsConditional or Other.IsConditional)) then
        Problems.Add(
          Step.FileName,
          Step.Line,
          Format(
            '%s: the step at %s:%d, %s, has the same target, and each would undo the other',
            [Step.Title, Other.FileName, Other.Line, Other.Title]
          )
        );
    Steps := Steps + [Step];
  end;
end;

function TProject.StepsFor(
  const RoleNames: TArray<string>;
  const HostVariables: TTomlTable;
  const Target: TTarget;
  const TargetProblems: TProblems
): TArray<TStep>;
begin
  Result := nil;
  var Base := TScope.Create(Target.Platform.Facts);
  Base.Secrets := FSecrets.Names;
  var Shared := Base
      .With_(FVariables)
      .With_(HostVariables)
      .With_(FGiven);
  for var Raw in FSteps do
    AddSteps(Result, Raw, Shared, Target, TargetProblems);
  for var Name in RoleNames do
  begin
    var Role := FindRole(Name);
    if Role = nil then
      Continue;
    var Scope := Base
        .With_(Role.Variables)
        .With_(Shared.Variables);
    for var Raw in Role.Steps do
      AddSteps(Result, Raw, Scope, Target, TargetProblems);
  end;
end;

procedure TProject.CheckAll;
begin
  var Target := TTarget.Create;
  Target.Platform := TNoPlatform.Create;
  Target.ProjectDirectory := FDirectory;
  var Used: TArray<string> := nil;
  for var Host in FHosts do
  begin
    StepsFor(Host.Roles, Host.Variables, Target, FProblems);
    Used := Used + Host.Roles;
  end;
  if Length(FHosts) = 0 then
    StepsFor(nil, nil, Target, FProblems);
  // A role may take variables from its hosts. Without any it has to do with its own
  for var Role in FRoles do
    if not Contains(Used, Role.Name) then
      StepsFor([Role.Name], nil, Target, FProblems);
end;

end.
