unit Puyrig.Project_test;

interface

implementation

uses
  Puy.Crypto,
  Puy.Testing,
  Puyrig.Common,
  Puyrig.Fields,
  Puyrig.Platform,
  Puyrig.Project,
  Puyrig.Steps,
  System.IOUtils,
  System.SysUtils;

type
  TSomeTarget = class(TRefObject, IPlatform)
    Arch: string;
    Host: string;
    function Facts: TFacts;
    function FindUser(const Name: string; out Id: Int64): Boolean;
    function FindGroup(const Name: string; out Id: Int64): Boolean;
    function HomeOf(const User: string): string;
    function LockPath: string;
    function StateDirectory: string;
  end;

  // A new directory, deleted at the end of the test
  TFolder = class(TRefObject)
  public
    Path: string;
    constructor Create;
    destructor Destroy; override;
    procedure Write(const Name, Text: string);
    function Problems: string;
  end;

function TSomeTarget.Facts: TFacts;
begin
  Result := UnknownFacts;
  Result.Known := True;
  Result.Arch := Arch;
  Result.Host := Host;
end;

function TSomeTarget.FindUser(const Name: string; out Id: Int64): Boolean;
begin
  Id := 0;
  Result := True;
end;

function TSomeTarget.FindGroup(const Name: string; out Id: Int64): Boolean;
begin
  Id := 0;
  Result := True;
end;

function TSomeTarget.HomeOf(const User: string): string;
begin
  Result := '/';
end;

function TSomeTarget.LockPath: string;
begin
  Result := '';
end;

function TSomeTarget.StateDirectory: string;
begin
  Result := '';
end;

constructor TFolder.Create;
begin
  Path := TPath.Combine(TPath.GetTempPath, 'puyrig-test-' + TCryptoRandom.Token(8));
  TDirectory.CreateDirectory(TPath.Combine(Path, 'roles'));
end;

destructor TFolder.Destroy;
begin
  TDirectory.Delete(Path, True);
  inherited;
end;

procedure TFolder.Write(const Name, Text: string);
begin
  TFile.WriteAllText(TPath.Combine(Path, Name), Text);
end;

function TFolder.Problems: string;
begin
  Result := string.Join(#10, TProject.Create(Path).Problems.Texts);
end;

function Titles(const Steps: TArray<TStep>): string;
begin
  Result := '';
  for var Step in Steps do
    Result := Result + Step.Title + ';';
end;

function StepsOf(
  const Project: TProject;
  const Roles: TArray<string>;
  const Arch: string;
  out Problems: string
): string;
begin
  var Target := TTarget.Create;
  var Platform := TSomeTarget.Create;
  Platform.Arch := Arch;
  Target.Platform := Platform;
  Target.ProjectDirectory := Project.Directory;
  var Found := TProblems.Create;
  Result := Titles(Project.StepsFor(Roles, nil, Target, Found));
  Problems := string.Join(#10, Found.Texts);
end;

[Test]
procedure ChoosesTheValues;
begin
  var Folder := TFolder.Create;
  Folder.Write(
    'puyrig.toml',
    '''
    [vars]
    a = "main"
    b = "main"
    '''
  );
  Folder.Write('puyrig.local.toml', '[vars]'#10'b = "local"');
  Folder.Write(
    'roles/r.toml',
    '''
    [vars]
    a = "role"
    c = "role"
    d = { amd64 = "x86_64", arm64 = "aarch64" }

    [[step]]
    file = "/{{a}}/{{b}}/{{c}}/{{ d }}/{{arch}}"
    content = "{{.Names}}"

    [[step]]
    link = "/{{item}}/{{x}}"
    target = "/"
    each = ["1", "2"]
    vars = { x = "own" }

    [[step]]
    link = "/{{item.name}}"
    target = "/"
    each = [{ name = "n" }]
    when = { arch = ["arm64"], distro = "ubuntu" }
    '''
  );
  Assert(Folder.Problems = '');
  var Project := TProject.Create(Folder.Path);
  var Problems: string;
  Assert(
    StepsOf(Project, ['r'], 'amd64', Problems) =
        'file /main/local/role/x86_64/amd64;link /1/own;link /2/own;'
  );
  Assert(
    StepsOf(Project, ['r'], 'arm64', Problems) =
        'file /main/local/role/aarch64/arm64;link /1/own;link /2/own;link /n;'
  );
  Assert(Project.SetVariable('a', 'given') and not Project.SetVariable('nothing', ''));
  Assert(StepsOf(Project, ['r'], 'amd64', Problems).StartsWith('file /given/local/'));
  Assert(Problems = '');
end;

[Test]
procedure KnowsWhatIsWrongOnlyOnOneTarget;
begin
  var Folder := TFolder.Create;
  Folder.Write(
    'puyrig.toml',
    '''
    [[step]]
    file = "/x"
    content = { amd64 = "a" }
    '''
  );
  Assert(Folder.Problems = '');
  var Problems: string;
  StepsOf(TProject.Create(Folder.Path), nil, 'arm64', Problems);
  Assert(Problems.Contains('puyrig.toml:3: `content`: there is no value for arm64'), Problems);
end;

procedure Refuse(const Text, Problem: string);
begin
  var Folder := TFolder.Create;
  Folder.Write('puyrig.toml', Text);
  var Found := Folder.Problems;
  Assert(Found.Contains(Problem), Found);
end;

[Test]
procedure NamesWhatIsWrongWithItsLine;
begin
  Refuse('a = 1'#10'b = "x', 'puyrig.toml:2: unterminated string');
  Refuse('[host.x]', 'puyrig.toml:1: `host`: there is no such item here; did you mean `hosts`?');
  Refuse('[hosts.-x]', 'cannot be the name of a host');
  Refuse('[hosts.x]'#10'ssh = "-oProxyCommand=x"', 'puyrig.toml:2: `ssh`: it cannot start with');
  Refuse('[hosts.x]'#10'roles = ["y"]', 'puyrig.toml:2: `roles`: there is no role `y`');
  Refuse('[vars]'#10'arch = "x"', 'puyrig.toml:2: `arch` cannot be the name of a variable');
  Refuse('[vars]'#10'a = "{{b}}"', 'puyrig.toml:2: `a`: a variable cannot be made of others');
  Refuse('[step]'#10'file = "/x"', 'puyrig.toml:1: write each step below a line [[step]]');
  Refuse(
    '[[step]]'#10'fiel = "/x"',
    'puyrig.toml:1: there is no step `fiel`; did you mean `file`?'
  );
  Refuse('[[step]]'#10'file = "/x"'#10'link = "/y"', 'puyrig.toml:1: a step does one thing');
  Refuse('[[step]]'#10'file = "x"'#10'content = ""', 'puyrig.toml:2: `file`: write the whole path');
  Refuse('[[step]]'#10'file = "/x"', 'puyrig.toml:1: write either `content` or `source`');
  Refuse(
    '[[step]]'#10'file = "/x"'#10'source = "../x"',
    'puyrig.toml:3: `source`: the file has to be'
  );
  Refuse('[[step]]'#10'file = "/x"'#10'source = "x"', 'puyrig.toml:3: `source`: there is no `x`');
  Refuse(
    '[[step]]'#10'file = "/x"'#10'content = "{{y}}"',
    'puyrig.toml:3: `content`: there is no variable `y`'
  );
  Refuse(
    '[[step]]'#10'file = "/x"'#10'content = ""'#10'mode = 755',
    'puyrig.toml:4: `mode`: put the value in quotes'
  );
  Refuse(
    '[[step]]'#10'file = "/x"'#10'state = "gone"',
    'puyrig.toml:3: `state`: use "present" or "absent"'
  );
  Refuse(
    '[[step]]'#10'file = "/x"'#10'state = "absent"'#10'mode = "0644"',
    'puyrig.toml:4: `mode`: not together'
  );
  Refuse('[[step]]'#10'directory = "/"'#10'state = "absent"', 'puyrig does not remove `/`');
  Refuse('[[step]]'#10'shell = "x"', 'puyrig.toml:1: a command needs `creates`');
  Refuse(
    '[[step]]'#10'shell = "x"'#10'always = true'#10'unless = "y"',
    'puyrig.toml:3: `always`: not together'
  );
  Refuse(
    '[[step]]'#10'shell = "x"'#10'always = "yes"',
    'puyrig.toml:3: `always`: use true or false'
  );
  Refuse('[[step]]'#10'shell = "{{item}}"'#10'always = true', 'only in a step with `each`');
end;

[Test]
procedure NamesWhatIsWrongWithTheSystem;
begin
  Refuse('[[step]]'#10'apt = "curl"', 'puyrig.toml:2: `apt`: expected a list');
  Refuse('[[step]]'#10'apt = ["curl", "x=1"]', '`x=1` is not the name of a package');
  Refuse('[[step]]'#10'apt = ["--purge"]', '`--purge` is not the name of a package');
  Refuse(
    '[[step]]'#10'apt = ["x"]'#10'debconf = [{ question = "a" }]',
    'puyrig.toml:3: `type` is missing'
  );
  Refuse('[[step]]'#10'ppa = "deadsnakes"', 'puyrig.toml:2: `ppa`: write it as "OWNER/NAME"');
  Refuse('[[step]]'#10'apt_repository = "x"'#10'uris = ["y"]'#10'key = "z"', '`suites` is missing');
  Refuse('[[step]]'#10'deb = "x"'#10'url = "https://x/y"'#10'version = "1"', '`sha256` is missing');
  Refuse(
    '[[step]]'#10'download = "/x"'#10'url = "ftp://x/y"'#10'unpinned = true',
    'puyrig.toml:3: `url`: use an address'
  );
  Refuse(
    '[[step]]'#10'download = "/x"'#10'url = "https://x/y"',
    'write unpinned = true to do without'
  );
  Refuse(
    '[[step]]'#10'download = "/x"'#10'url = "https://x/y"'#10'sha256 = "12"',
    'puyrig.toml:4: `sha256`: a SHA-256 has'
  );
  Refuse('[[step]]'#10'service = "x"', 'puyrig.toml:1: say what the service should be');
  Refuse('[[step]]'#10'service = "-x"'#10'running = true', '`-x` is not the name of a unit');
  Refuse(
    '[[step]]'#10'service = "x"'#10'restart_on = ["y"]',
    'puyrig.toml:3: `restart_on`: write whole paths'
  );
  Refuse('[[step]]'#10'user = "A b"', '`A b` cannot be a name');
  Refuse('[[step]]'#10'user = "root"'#10'state = "absent"', 'puyrig does not remove root');
  Refuse(
    '[[step]]'#10'user = "a"'#10'authorized_keys = ["none"]',
    '`none` is neither a public key nor a file'
  );
  Refuse('[[step]]'#10'timezone = "../x"', 'write it like "Asia/Tokyo"');
  Refuse('[[step]]'#10'locale = "ja"', 'write it like "ja_JP.UTF-8"');
  // `group` is a step only by itself
  Refuse('[[step]]'#10'group = "a"'#10'mode = "0644"', '`mode`: there is no such item here');
end;

[Test]
procedure ChecksSecrets;
begin
  Refuse('[secrets]'#10'a = "pa55"', 'puyrig.toml:2: `a`: say where the secret comes from');
  Refuse(
    '[secrets]'#10'a = { env = "A", file = "b" }',
    'write one of `env`, `file`, `command` and `prompt`'
  );
  Refuse(
    '[[step]]'#10'shell = "x"'#10'always = true'#10'env = { P = { secret = "a" } }',
    'puyrig.toml:4: `env`: there is no secret `a`'
  );
  // Arguments show in the list of processes
  Refuse(
    '[secrets]'#10'a = { env = "A" }'#10'[[step]]'#10'shell = "echo {{a}}"'#10'always = true',
    'there is no variable `a`'
  );
  // A PPA is only for Ubuntu
  Refuse('[secrets]'#10'a = 1', 'say where the secret comes from');
end;

[Test]
procedure ReadsHosts;
begin
  var Folder := TFolder.Create;
  Folder.Write('roles/r.toml', '');
  Folder.Write(
    'puyrig.toml',
    '''
    parallel = 5
    [secrets]
    all = { command = ["pass", "{{host}}"] }
    one = { prompt = "Password of db" }
    [sudo]
    password = "all"
    [hosts."web[08-11]"]
    ssh = "me@{{host}}.example.com"
    roles = ["r"]
    tags = ["web"]
    [hosts.web09]
    tags = ["web", "first"]
    sudo = false
    [hosts.db]
    sudo_password = "one"
    '''
  );
  Folder.Write('puyrig.local.toml', 'parallel = 7'#10'[hosts.db]'#10'ssh = "db.local"');
  Assert(Folder.Problems = '', Folder.Problems);
  var Project := TProject.Create(Folder.Path);
  Assert((Length(Project.Hosts) = 5) and (Project.Parallel = 7) and (Project.SudoPassword = 'all'));
  Assert(Project.Hosts[0].Address = 'me@web08.example.com');
  Assert(Project.FindHost('web11').Roles[0] = 'r');
  Assert(Project.FindHost('web09').WithoutSudo and (Length(Project.FindHost('web09').Tags) = 2));
  Assert(Project.FindHost('web10').Tags[0] = 'web');
  Assert(
    (Project.FindHost('db').Address = 'db.local') and (Project.FindHost('db').SudoPassword = 'one')
  );
  Refuse('[hosts."web[5-3]"]', '`web[5-3]` stands for no host');
  Refuse('parallel = 0', '`parallel`: use a number from 1 to 1000');
  Refuse('[sudo]'#10'password = "x"', 'there is no secret `x`');
end;

[Test]
procedure SendsOnlyWhatAHostNeeds;
begin
  var Folder := TFolder.Create;
  Folder.Write('t.conf', '{{a}} {{b}} {{host}}');
  Folder.Write(
    'puyrig.toml',
    '''
    [vars]
    a = "main"
    b = "all"
    [secrets]
    used = { env = "PATH" }
    unused = { env = "PATH" }
    [hosts.one]
    roles = ["r"]
    vars = { b = "of one" }
    [hosts.other]
    ssh = "secret-customer"
    '''
  );
  Folder.Write(
    'roles/r.toml',
    '''
    [vars]
    a = "role"
    c = { amd64 = "x86", arm64 = "arm" }

    [[step]]
    file = "/{{a}}/{{b}}/{{c}}/{{host}}"
    source = "t.conf"
    template = true

    # a comment
    [[step]]
    shell = "x"
    env = { S = { secret = "used" } }
    unless = "several\nlines \"quoted\""
    when = { host = "one" }
    '''
  );
  Assert(Folder.Problems = '', Folder.Problems);
  var Project := TProject.Create(Folder.Path);
  var Host := Project.FindHost('one');
  var Platform := TSomeTarget.Create;
  Platform.Arch := 'arm64';
  Platform.Host := 'one';
  var Target := TTarget.Create;
  Target.Platform := Platform;
  Target.ProjectDirectory := Project.Directory;
  Target.Needs := TNeeds.Create;
  var Problems := TProblems.Create;
  var Here := Project.StepsFor(Host.Roles, Host.Variables, Target, Problems);
  Assert((Length(Here) = 2) and (Length(Problems.Texts) = 0));
  Assert((Length(Target.Needs.Files) = 1) and (Target.Needs.Files[0] = 't.conf'));
  Assert((Length(Target.Needs.Secrets) = 1) and (Target.Needs.Secrets[0] = 'used'));

  var Text := Project.Pack(Host, Target.Needs, ['value']);
  for var Private_ in ['customer', 'unused', 'PATH'] do
    Assert(not Text.Contains(Private_), Text);
  var Roles: TArray<string>;
  var There := TProject.Unpack(Text, Folder.Path, Roles);
  Target.Needs := nil;
  var Steps := There.StepsFor(Roles, nil, Target, Problems);
  Assert(Length(Problems.Texts) = 0, string.Join(#10, Problems.Texts));
  Assert(Titles(Steps) = 'file /main/of one/arm/one;shell x;');
  Assert(Titles(Steps) = Titles(Here));
  for var I := 0 to High(Steps) do
    Assert((Steps[I].Line = Here[I].Line) and (Steps[I].FileName = 'roles/r.toml'));
  Assert(There.Secrets.Value('used') = 'value');
end;

[Test]
procedure ReadsTasks;
begin
  var Folder := TFolder.Create;
  TDirectory.CreateDirectory(TPath.Combine(Folder.Path, 'tasks'));
  Folder.Write(
    'puyrig.toml',
    '''
    [hosts.a]
    tags = ["web"]
    vars = { place = "of a" }
    [hosts.b]
    [[step]]
    link = "/main"
    target = "/"
    '''
  );
  Folder.Write(
    'tasks/deploy.toml',
    '''
    hosts = ["tag:web"]
    serial = 1
    [vars]
    version = "1"

    [[local]]
    command = ["build", "{{version}}"]

    [[step]]
    directory = "/srv/{{place}}"
    source = "not-there-yet"

    [[step]]
    shell = "echo {{version}} {{host}}"

    [[step]]
    restart = "app"
    '''
  );
  Assert(Folder.Problems = '', Folder.Problems);
  var Project := TProject.Create(Folder.Path);
  var Task := Project.FindTask('deploy');
  Assert((Task.Serial = 1) and (Length(Project.ChooseHosts(Task.HostNames)) = 1));
  Assert(Project.SetVariable('version', '2'));
  var Platform := TSomeTarget.Create;
  Platform.Arch := 'amd64';
  Platform.Host := 'a';
  var Target := TTarget.Create;
  Target.Platform := Platform;
  Target.ProjectDirectory := Project.Directory;
  var Problems := TProblems.Create;
  Assert(Titles(Project.LocalStepsOf(Task, Target, Problems)) = 'command build 2;');
  // When it is time to send it, it has to be there. The steps for all hosts are not part of a task
  var Host := Project.FindHost('a');
  Project.StepsFor(nil, Host.Variables, Target, Problems, Task);
  Assert(string.Join('', Problems.Texts).Contains('tasks/deploy.toml:11: `source`: there is no'));
  Folder.Write('not-there-yet', '');
  TFile.Delete(TPath.Combine(Folder.Path, 'not-there-yet'));
  TDirectory.CreateDirectory(TPath.Combine(Folder.Path, 'not-there-yet'));
  Problems := TProblems.Create;
  Target.Needs := TNeeds.Create;
  var Expected := 'directory /srv/of a;shell echo 2 a;restart app.service;';
  Assert(Titles(Project.StepsFor(nil, Host.Variables, Target, Problems, Task)) = Expected);
  // The other end knows that it is a task, too
  var Roles: TArray<string>;
  var There := TProject.Unpack(Project.Pack(Host, Target.Needs, nil, Task), Folder.Path, Roles);
  Assert(Titles(There.StepsFor(Roles, nil, Target, Problems)) = Expected);
  Assert(Length(Problems.Texts) = 0, string.Join(#10, Problems.Texts));
end;

[Test]
procedure NamesWhatIsWrongWithTasks;
begin
  var Folder := TFolder.Create;
  TDirectory.CreateDirectory(TPath.Combine(Folder.Path, 'tasks'));
  Folder.Write('puyrig.toml', '[[step]]'#10'restart = "x"');
  Folder.Write(
    'tasks/t.toml',
    '''
    hosts = ["nobody"]
    serial = "1"
    [[local]]
    file = "/x"
    content = ""
    [[local]]
    shell = "{{arch}}"
    [[local]]
    shell = "x"
    dir = "../x"
    '''
  );
  var Found := Folder.Problems;
  for var Problem in [
    'puyrig.toml:2: `restart`: only in a task',
    'tasks/t.toml:1: `hosts`: there is no host `nobody`',
    'tasks/t.toml:2: `serial`: use a number',
    'tasks/t.toml:3: [[local]] takes only `command` and `shell`',
    'tasks/t.toml:7: `shell`: `{{arch}}` is about a target',
    'tasks/t.toml:10: `dir`: a directory of the project'
  ] do
    Assert(Found.Contains(Problem), Problem + #10 + Found);
end;

[Test]
procedure RefusesStepsThatFight;
begin
  var Two := '[[step]]'#10'file = "/etc/x"'#10'content = "a"'#10'[[step]]'#10;
  Refuse(
    Two + 'file = "/etc//x/"'#10'content = "b"',
    'puyrig.toml:4: file /etc/x: the step at puyrig.toml:1'
  );
  Refuse(Two + 'block = "/etc/x"'#10'name = "n"'#10'content = "b"', 'each would undo the other');
  // On one target there is only one of them
  var Folder := TFolder.Create;
  Folder.Write(
    'puyrig.toml',
    Two + 'file = "/etc/x"'#10'content = "b"'#10'when = { family = "redhat" }'
  );
  Assert(Folder.Problems = '');
end;

[Test]
procedure ChecksTemplates;
begin
  var Folder := TFolder.Create;
  Folder.Write('t.conf', 'one'#10'two {{three}}'#10);
  Folder.Write(
    'puyrig.toml',
    '[[step]]'#10'file = "/x"'#10'source = "t.conf"'#10'template = true'
  );
  Assert(Folder.Problems = 't.conf:2: there is no variable `three`');
end;

[Test]
procedure ChecksRolesWithTheVariablesOfTheirHosts;
begin
  var Folder := TFolder.Create;
  Folder.Write('roles/r.toml', '[[step]]'#10'link = "/x"'#10'target = "{{port}}"');
  Folder.Write('puyrig.toml', '[hosts.a]'#10'roles = ["r"]'#10'vars = { port = 1 }');
  Assert(Folder.Problems = '');
  Folder.Write('puyrig.local.toml', '[hosts.b]'#10'roles = ["r"]');
  Assert(Folder.Problems = 'roles/r.toml:3: `target`: there is no variable `port`');
end;

end.
