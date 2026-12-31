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
    // step or local
    Key: string;
    Index: Integer;
  end;

  TRole = class(TRefObject)
  public
    Name: string;
    Variables: TTomlTable;
    Steps: TArray<TRawStep>;
    // One of tasks/NAME.toml, which may do the same each time. The rest is only for these
    IsTask: Boolean;
    LocalSteps: TArray<TRawStep>;
    // Names or tag:NAME, none for whatever the user says
    HostNames: TArray<string>;
    // How many hosts at the same time, with an end at the first failure. 0 for as many as usual
    Serial: Integer;
  end;

  THost = class(TRefObject)
  public
    Name: string;
    // What to give to ssh
    Address: string;
    Roles: TArray<string>;
    Tags: TArray<string>;
    Variables: TTomlTable;
    WithoutSudo: Boolean;
    // The name of the secret with the password for sudo, or empty for that of the project
    SudoPassword: string;
  end;

  // Stands in for the target while there is none
  TNoPlatform = class(TRefObject, IPlatform)
  public
    function Facts: TFacts;
    function FindUser(const Name: string; out Id: Int64): Boolean;
    function FindGroup(const Name: string; out Id: Int64): Boolean;
    function HomeOf(const User: string): string;
    function LockPath: string;
    function StateDirectory: string;
  end;

  TProject = class(TRefObject)
  private
    FVariables: TTomlTable;
    FSteps: TArray<TRawStep>;
    FRoles: TArray<TRole>;
    FTasks: TArray<TRole>;
    FHosts: TArray<THost>;
    FProblems: TProblems;
    FSecrets: TSecrets;
    FSudoPassword: string;
    FParallel: Integer;
    FDirectory: string;
    function LoadSource(const Name: string): TSource;
    function ReadVariables(const Source: TSource; const Path: TArray<string>): TTomlTable;
    function ReadSteps(const Source: TSource; const Key: string = 'step'): TArray<TRawStep>;
    procedure ReadHosts(const Source: TSource);
    procedure ReadHost(
      const Source: TSource;
      const Path: TArray<string>;
      const Name: string;
      const Table: TTomlTable
    );
    procedure RefuseOthers(const Source: TSource; const Allowed: TArray<string>);
    procedure ReadSecrets(const Source: TSource);
    procedure ReadConnection(const Source: TSource);
    procedure ReadMain;
    procedure ReadLocal;
    procedure ReadRoles;
    procedure ReadTasks;
    procedure CheckTasks(const Target: TTarget);
    function ScopeOf(
      const Role: TRole;
      const HostVariables: TTomlTable;
      const Target: TTarget
    ): TScope;
    procedure CheckAll;
    procedure CheckSudo;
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
    function FindHost(const Name: string): THost;
    // What a target needs for its steps, without the other hosts and without where the secrets come from.
    // Values are those of the secrets in Needs
    function Pack(
      const Host: THost;
      const Needs: TNeeds;
      const Values: TArray<string>;
      const Task: TRole = nil
    ): string;
    // The other end. RoleNames gets the roles of the host
    constructor Unpack(const Text, Directory: string; out RoleNames: TArray<string>);
    // Sets a variable for all hosts, above all other values of it. False when there is none of that name
    function SetVariable(const Name, Value: string): Boolean;
    // The steps for a target: those of the project, and then those of the roles. What is wrong on this
    // target only goes to TargetProblems. For a task, only its own steps
    function StepsFor(
      const RoleNames: TArray<string>;
      const HostVariables: TTomlTable;
      const Target: TTarget;
      const TargetProblems: TProblems;
      const Task: TRole = nil
    ): TArray<TStep>;
    // The commands of a task for this computer
    function LocalStepsOf(
      const Task: TRole;
      const Target: TTarget;
      const TargetProblems: TProblems
    ): TArray<TStep>;
    // Those with one of Names, each a name or tag:NAME, in the order of the project
    function ChooseHosts(const Names: TArray<string>): TArray<THost>;
    // The first of Names that is not there, or empty
    function UnknownHost(const Names: TArray<string>): string;
    function FindTask(const Name: string): TRole;
    property Tasks: TArray<TRole> read FTasks;
    property Problems: TProblems read FProblems;
    property Roles: TArray<TRole> read FRoles;
    property Hosts: TArray<THost> read FHosts;
    property Steps: TArray<TRawStep> read FSteps;
    property Directory: string read FDirectory;
    property Secrets: TSecrets read FSecrets;
    // The name of a secret, or empty to ask
    property SudoPassword: string read FSudoPassword;
    // How many hosts at the same time, 0 if the project does not say
    property Parallel: Integer read FParallel;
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
  System.JSON,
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
    'shell',
    'start',
    'stop',
    'restart',
    'reload'
  ];
  RolesDirectory = 'roles';
  TasksDirectory = 'tasks';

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
    'start', 'stop', 'restart', 'reload': Result := TActionStep.Create(Kind);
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
  ReadTasks;
  CheckSudo;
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
            string.Join(', ', FactNames + ['item'])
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

function TProject.ReadSteps(
  const Source: TSource;
  const Key: string = 'step'
): TArray<TRawStep>;
begin
  Result := nil;
  var Value: TTomlValue;
  if not Source.Root.TryGetValue(Key, Value) then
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
        Raw.Key := Key;
        Raw.Index := I;
        Result := Result + [Raw];
      end;
      Exit;
    end;
  end;
  FProblems.Add(
    Source.Name,
    Source.Lines.Find([Key]),
    'write each step below a line [[' + Key + ']]'
  );
end;

// `web[01-12]` stands for web01 to web12
function HostNames(const Pattern: string): TArray<string>;
begin
  var Match := TRegEx.Match(Pattern, '^(.*)\[([0-9]+)-([0-9]+)\](.*)$');
  if not Match.Success then
    Exit([Pattern]);
  Result := nil;
  var Digits := Length(Match.Groups[2].Value);
  if (Digits > 4) or (Length(Match.Groups[3].Value) > 4) then
    Exit;
  for var Number := Match.Groups[2].Value.ToInteger to Match.Groups[3].Value.ToInteger do
    Result := Result +
        [Match.Groups[1].Value + Number.ToString.PadLeft(Digits, '0') + Match.Groups[4].Value];
end;

procedure TProject.ReadHosts(const Source: TSource);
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
    var Names := HostNames(Pair.Key);
    if Length(Names) = 0 then
      FProblems.Add(
        Source.Name,
        Line,
        '`' + Pair.Key + '` stands for no host; write it like `web[01-12]`'
      );
    for var Name in Names do
    begin
      // It becomes an argument of ssh, which must not take it for an option
      if not TRegEx.IsMatch(Name, '^[A-Za-z0-9_][A-Za-z0-9_.-]*$') then
      begin
        FProblems.Add(
          Source.Name,
          Line,
          '`' + Name + '` cannot be the name of a host; use letters, digits, `.`, `_` and `-`'
        );
        Continue;
      end;
      ReadHost(Source, Path, Name, Pair.Value.AsTable);
    end;
  end;
end;

// Adds the host, or changes one that is there
procedure TProject.ReadHost(
  const Source: TSource;
  const Path: TArray<string>;
  const Name: string;
  const Table: TTomlTable
);
begin
  var Host := FindHost(Name);
  if Host = nil then
  begin
    Host := THost.Create;
    Host.Name := Name;
    Host.Address := Name;
    Host.Variables := TTomlTable.Create;
    FHosts := FHosts + [Host];
  end;
  var Facts := UnknownFacts;
  Facts.Host := Name;
  var Fields := TFields.Create(Table, Source, Path, TScope.Create(Facts), FProblems);
  if Fields.Has('ssh') then
  begin
    Host.Address := Fields.Needed('ssh');
    if Host.Address.StartsWith('-') then
      Fields.Wrong('ssh', 'it cannot start with `-`');
  end;
  if Fields.Has('tags') then
    Host.Tags := Fields.Texts('tags');
  if Fields.Has('sudo') then
    Host.WithoutSudo := not Fields.Flag('sudo');
  if Fields.Has('sudo_password') then
    Host.SudoPassword := Fields.Needed('sudo_password');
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

function TProject.FindHost(const Name: string): THost;
begin
  Result := nil;
  for var Host in FHosts do
    if Host.Name = Name then
      Result := Host;
end;

procedure TProject.ReadConnection(const Source: TSource);
begin
  var Value: TTomlValue;
  if Source.Root.TryGetValue('parallel', Value) then
    if (Value.Kind = TTomlKind.tkInteger) and (Value.AsInt64 >= 1) and (Value.AsInt64 <= 1000) then
      FParallel := Integer(Value.AsInt64)
    else
      FProblems.Add(
        Source.Name,
        Source.Lines.Find(['parallel']),
        '`parallel`: use a number from 1 to 1000, without quotes'
      );
  if not Source.Root.TryGetValue('sudo', Value) then
    Exit;
  if Value.Kind <> TTomlKind.tkTable then
  begin
    FProblems.Add(Source.Name, Source.Lines.Find(['sudo']), 'write it below [sudo]');
    Exit;
  end;
  var Fields := TFields.Create(
    Value.AsTable,
    Source,
    ['sudo'],
    TScope.Create(UnknownFacts),
    FProblems
  );
  FSudoPassword := Fields.Needed('password');
  Fields.Finish;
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
    for var Key in ['env', 'file', 'command', 'prompt'] do
      if Fields.Has(Key) then
        Inc(Count);
    if Count <> 1 then
      Fields.Wrong('', '`' + Pair.Key + '`: write one of `env`, `file`, `command` and `prompt`')
    else if Fields.Has('env') then
    begin
      Secret.Source := TSecretSource.Environment;
      Secret.Place := Fields.Needed('env');
    end
    else if Fields.Has('prompt') then
    begin
      Secret.Source := TSecretSource.Prompt;
      Secret.Place := Fields.Needed('prompt');
    end
    else if Fields.Has('file') then
    begin
      Secret.Source := TSecretSource.File_;
      Secret.Place := Fields.Needed('file');
    end
    else
    begin
      Secret.Source := TSecretSource.Command;
      // `{{host}}` stays for the time when the host is known
      Secret.Arguments := Fields.Verbatim('command');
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
  RefuseOthers(Source, ['vars', 'hosts', 'secrets', 'sudo', 'parallel', 'step']);
  FVariables := ReadVariables(Source, ['vars']);
  FSteps := ReadSteps(Source);
  ReadSecrets(Source);
  ReadConnection(Source);
  ReadHosts(Source);
end;

procedure TProject.ReadLocal;
begin
  if not TFile.Exists(TPath.Combine(FDirectory, LocalFile)) then
    Exit;
  var Source := LoadSource(LocalFile);
  if Source = nil then
    Exit;
  RefuseOthers(Source, ['vars', 'hosts', 'secrets', 'sudo', 'parallel']);
  ReadSecrets(Source);
  ReadConnection(Source);
  for var Pair in ReadVariables(Source, ['vars']) do
    FVariables[Pair.Key] := Pair.Value;
  ReadHosts(Source);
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
  for var Task in FTasks do
    Result := Result or Task.Variables.ContainsKey(Name);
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
  var Path: TArray<string> := [Raw.Key, Raw.Index.ToString];
  var Table := Raw.Source.Root[Raw.Key].AsArray[Raw.Index].AsTable;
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

  if Scope.IsHere and (Kind <> 'command') and (Kind <> 'shell') then
  begin
    Problems.Add(Raw.Source.Name, Line, '[[local]] takes only `command` and `shell`');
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

// Role is nil for the steps in puyrig.toml
function TProject.ScopeOf(
  const Role: TRole;
  const HostVariables: TTomlTable;
  const Target: TTarget
): TScope;
begin
  var Base := TScope.Create(Target.Platform.Facts);
  Base.Secrets := FSecrets.Names;
  if Target.Needs <> nil then
    Base.Needs := Target.Needs;
  if Role <> nil then
  begin
    Base.IsTask := Role.IsTask;
    Base.MayBeMade := (Length(Role.LocalSteps) > 0) and not Target.Platform.Facts.Known;
    Base := Base.With_(Role.Variables);
  end;
  Result := Base
      .With_(FVariables)
      .With_(HostVariables)
      .With_(FGiven);
end;

function TProject.StepsFor(
  const RoleNames: TArray<string>;
  const HostVariables: TTomlTable;
  const Target: TTarget;
  const TargetProblems: TProblems;
  const Task: TRole = nil
): TArray<TStep>;
begin
  Result := nil;
  var Chosen: TArray<TRole> := [Task];
  if Task = nil then
  begin
    for var Raw in FSteps do
      AddSteps(Result, Raw, ScopeOf(nil, HostVariables, Target), Target, TargetProblems);
    Chosen := nil;
    for var Name in RoleNames do
      if FindRole(Name) <> nil then
        Chosen := Chosen + [FindRole(Name)];
  end;
  for var Role in Chosen do
  begin
    var Scope := ScopeOf(Role, HostVariables, Target);
    for var Raw in Role.Steps do
      AddSteps(Result, Raw, Scope, Target, TargetProblems);
  end;
end;

function TProject.LocalStepsOf(
  const Task: TRole;
  const Target: TTarget;
  const TargetProblems: TProblems
): TArray<TStep>;
begin
  Result := nil;
  var Scope := ScopeOf(Task, nil, Target).With_(nil);
  Scope.IsHere := True;
  for var Raw in Task.LocalSteps do
    AddSteps(Result, Raw, Scope, Target, TargetProblems);
end;

function TProject.FindTask(const Name: string): TRole;
begin
  Result := nil;
  for var Task in FTasks do
    if Task.Name = Name then
      Result := Task;
end;

function TProject.UnknownHost(const Names: TArray<string>): string;
begin
  for var Name in Names do
  begin
    var IsKnown := FindHost(Name) <> nil;
    if Name.StartsWith('tag:') then
      for var Host in FHosts do
        IsKnown := IsKnown or Contains(Host.Tags, Name.Substring(4));
    if not IsKnown then
      Exit(Name);
  end;
  Result := '';
end;

function TProject.ChooseHosts(const Names: TArray<string>): TArray<THost>;
begin
  Result := nil;
  for var Host in FHosts do
  begin
    var IsChosen := Contains(Names, Host.Name);
    for var Tag in Host.Tags do
      IsChosen := IsChosen or Contains(Names, 'tag:' + Tag);
    if IsChosen then
      Result := Result + [Host];
  end;
end;

procedure TProject.ReadTasks;
begin
  var Parent := TPath.Combine(FDirectory, TasksDirectory);
  if not TDirectory.Exists(Parent) then
    Exit;
  for var Path in TDirectory.GetFiles(Parent, '*.toml') do
  begin
    var Task := TRole.Create;
    Task.Name := TPath.GetFileNameWithoutExtension(Path);
    Task.IsTask := True;
    Task.Variables := TTomlTable.Create;
    FTasks := FTasks + [Task];
    var Source := LoadSource(TasksDirectory + '/' + TPath.GetFileName(Path));
    if Source = nil then
      Continue;
    RefuseOthers(Source, ['vars', 'hosts', 'serial', 'local', 'step']);
    Task.Variables := ReadVariables(Source, ['vars']);
    Task.Steps := ReadSteps(Source);
    Task.LocalSteps := ReadSteps(Source, 'local');
    var Fields := TFields.Create(Source.Root, Source, [], TScope.Create(UnknownFacts), FProblems);
    if Fields.Has('hosts') then
    begin
      Task.HostNames := Fields.Texts('hosts');
      var Unknown := UnknownHost(Task.HostNames);
      if Unknown <> '' then
        Fields.Wrong('hosts', 'there is no host `' + Unknown + '` in the project');
    end;
    var Value := Fields.Raw('serial');
    if Value <> nil then
      if (Value.Kind = TTomlKind.tkInteger) and (Value.AsInt64 >= 1) and
          (Value.AsInt64 <= 1000) then
        Task.Serial := Integer(Value.AsInt64)
      else
        Fields.Wrong('serial', 'use a number from 1 to 1000, without quotes');
  end;
end;

procedure TProject.CheckTasks(const Target: TTarget);
begin
  for var Task in FTasks do
  begin
    LocalStepsOf(Task, Target, FProblems);
    var Hosts := ChooseHosts(Task.HostNames);
    for var Host in Hosts do
      StepsFor(nil, Host.Variables, Target, FProblems, Task);
    if Length(Hosts) = 0 then
      StepsFor(nil, nil, Target, FProblems, Task);
  end;
end;

// The secrets may be in the other file, so only when all are known
procedure TProject.CheckSudo;
begin
  var Names := FSecrets.Names;
  var Used: TArray<string> := [FSudoPassword];
  for var Host in FHosts do
    Used := Used + [Host.SudoPassword];
  for var Name in Used do
    if (Name <> '') and not Contains(Names, Name) then
      FProblems.Add(
        MainFile,
        1,
        'the password for sudo: there is no secret `' + Name + '`; add it below [secrets]'
      );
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
  CheckTasks(Target);
end;

// The part of a source that has steps, with their lines
function PackSource(const Name: string; const Steps: TArray<TRawStep>): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.AddPair('name', Name);
  if Length(Steps) = 0 then
    Exit;
  var Source := Steps[0].Source;
  Result.AddPair('file', Source.Name);
  var Table := TTomlTable.Create;
  Table['step'] := Source.Root['step'];
  Result.AddPair('toml', Table.ToToml);
  var Lines := TJSONArray.Create;
  for var Line in Source.Lines.Export('step') do
    Lines.Add(Line);
  Result.AddPair('lines', Lines);
end;

function TProject.Pack(
  const Host: THost;
  const Needs: TNeeds;
  const Values: TArray<string>;
  const Task: TRole = nil
): string;
begin
  var Root := TJSONObject.Create;
  // All that are stronger than those of the roles, already put together
  var Variables := TScope.Create(UnknownFacts)
      .With_(FVariables)
      .With_(Host.Variables)
      .With_(FGiven)
      .Variables;
  Root.AddPair('variables', Variables.ToToml);
  var Chosen: TArray<TRole> := [Task];
  if Task = nil then
  begin
    Chosen := nil;
    for var Name in Host.Roles do
      Chosen := Chosen + [FindRole(Name)];
    Root.AddPair('main', PackSource('', FSteps));
  end
  else
    Root.AddPair('main', PackSource('', nil));
  var Roles := TJSONArray.Create;
  for var Role in Chosen do
  begin
    var Packed_ := PackSource(Role.Name, Role.Steps);
    Packed_.AddPair('is_task', Role.IsTask);
    Packed_.AddPair('variables', Role.Variables.ToToml);
    Roles.Add(Packed_);
  end;
  Root.AddPair('roles', Roles);
  var Secrets_ := TJSONObject.Create;
  for var I := 0 to High(Needs.Secrets) do
    Secrets_.AddPair(Needs.Secrets[I], Values[I]);
  Root.AddPair('secrets', Secrets_);
  Result := Root.ToJSON;
end;

function UnpackSteps(const Packed_: TJSONObject): TArray<TRawStep>;
begin
  Result := nil;
  var Text: string;
  if not Packed_.TryGetValue<string>('toml', Text) then
    Exit;
  var Positions: TArray<string> := nil;
  for var Line in Packed_.GetValue('lines') as TJSONArray do
    Positions := Positions + [Line.Value];
  var Source := TSource.CreateFrom(Packed_.GetValue<string>('file'), Text, Positions);
  for var I := 0 to Source.Root['step'].AsArray.Count - 1 do
  begin
    var Raw := Default(TRawStep);
    Raw.Key := 'step';
    Raw.Source := Source;
    Raw.Index := I;
    Result := Result + [Raw];
  end;
end;

constructor TProject.Unpack(
  const Text, Directory: string;
  out RoleNames: TArray<string>
);
begin
  FDirectory := Directory;
  FProblems := TProblems.Create;
  FSecrets := TSecrets.Create(Directory);
  FGiven := TTomlTable.Create;
  RoleNames := nil;
  var Root := TJSONObject.ParseJSONValue(Text) as TJSONObject;
  FVariables := TToml.Parse(Root.GetValue<string>('variables'));
  FSteps := UnpackSteps(Root.GetValue('main') as TJSONObject);
  for var Item in Root.GetValue('roles') as TJSONArray do
  begin
    var Packed_ := Item as TJSONObject;
    var Role := TRole.Create;
    Role.Name := Packed_.GetValue<string>('name');
    Role.Variables := TToml.Parse(Packed_.GetValue<string>('variables'));
    Role.Steps := UnpackSteps(Packed_);
    Role.IsTask := Packed_.GetValue<Boolean>('is_task');
    FRoles := FRoles + [Role];
    RoleNames := RoleNames + [Role.Name];
  end;
  for var Pair in Root.GetValue('secrets') as TJSONObject do
  begin
    var Secret := Default(TSecret);
    Secret.Name := Pair.JsonString.Value;
    FSecrets.Add(Secret);
    FSecrets.Give(Secret.Name, Pair.JsonValue.Value);
  end;
end;

end.
