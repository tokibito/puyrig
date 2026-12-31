unit Puyrig.Runner_test;

interface

implementation

uses
  Puy.Crypto,
  Puy.Net.HttpServer,
  Puy.Net.Sockets,
  Puy.OS,
  Puy.Tar,
  Puy.Tasks,
  Puy.Testing,
  Puyrig.Common,
  Puyrig.Fields,
  Puyrig.Linux,
  Puyrig.Project,
  Puyrig.Runner,
  Puyrig.State,
  Puyrig.Steps,
  System.Classes,
  System.Hash,
  System.IOUtils,
  System.SysUtils,
  System.ZLib;

type
  // A project and an empty directory to set up. Both are deleted at the end of the test
  TWork = class(TRefObject)
  public
    Path: string;
    Log: string;
    constructor Create;
    destructor Destroy; override;
    function Out_(const Name: string): string;
    procedure Write(const Name, Text: string);
    // Text is the project; OUT in it stands for the directory to set up
    function Run(const Text: string; Mode: TMode = TMode.Apply): TSummary;
    // Runs it twice, and the second time nothing may change
    procedure Settles(const Text: string; Changes: Integer);
  end;

function HashOf(const Data: TBytes): string;
begin
  var Digest := THashSHA2.Create;
  Digest.Update(Data, Length(Data));
  Result := Digest.HashAsString;
end;

constructor TWork.Create;
begin
  // These steps are for Linux
  if OnWindows or OnMacOS then
    Skip('only on Linux');
  Path := TPath.Combine(TPath.GetTempPath, 'puyrig-test-' + TCryptoRandom.Token(8));
  TDirectory.CreateDirectory(TPath.Combine(Path, 'out'));
end;

destructor TWork.Destroy;
begin
  if Path <> '' then
    TDirectory.Delete(Path, True);
  inherited;
end;

function TWork.Out_(const Name: string): string;
begin
  Result := TPath.Combine(Path, 'out', Name);
end;

procedure TWork.Write(const Name, Text: string);
begin
  TDirectory.CreateDirectory(TPath.GetDirectoryName(TPath.Combine(Path, Name)));
  TFile.WriteAllText(TPath.Combine(Path, Name), Text);
end;

function TWork.Run(const Text: string; Mode: TMode = TMode.Apply): TSummary;
begin
  Write('puyrig.toml', Text.Replace('OUT', TPath.Combine(Path, 'out')));
  var Project := TProject.Create(Path);
  Assert(Length(Project.Problems.Texts) = 0, string.Join(#10, Project.Problems.Texts));
  var Target := TTarget.Create;
  Target.Platform := TLinux.Create('test');
  Target.ProjectDirectory := Path;
  Target.Secrets := Project.Secrets;
  Target.State := TState.Create(TPath.Combine(Path, 'state/state.json'));
  Log := '';
  var Lines := '';
  Result := RunSteps(
    Project.StepsFor(nil, nil, Target, TProblems.Create),
    Target,
    Mode,
    procedure(Report: TReport)
    begin
      Lines := Lines + Report.Text + #10;
    end
  );
  Log := Lines;
end;

procedure TWork.Settles(const Text: string; Changes: Integer);
begin
  var First := Run(Text);
  Assert(not First.Failed and (First.Changed = Changes), Log);
  var Second := Run(Text);
  Assert(not Second.Failed and (Second.Changed = 0), Log);
end;

[Test]
procedure WritesFiles;
begin
  var Work := TWork.Create;
  Work.Write('t', 'I am {{distro}}{{.x}}'#10);
  var Text := '''
    [[step]]
    file = "OUT/a"
    content = "one\n"
    mode = "0640"

    [[step]]
    file = "OUT/t"
    source = "t"
    template = true

    [[step]]
    file = "OUT/gone"
    state = "absent"
    ''';
  TFile.WriteAllText(Work.Out_('gone'), '');
  // A plan changes nothing
  Assert(Work.Run(Text, TMode.Plan).Changed = 3);
  Assert(TFile.Exists(Work.Out_('gone')) and not TFile.Exists(Work.Out_('a')));
  Work.Settles(Text, 3);
  Assert(TFile.ReadAllText(Work.Out_('a')) = 'one'#10);
  Assert(TFile.ReadAllText(Work.Out_('t')).EndsWith('{{.x}}'#10));
  Assert(not TFile.ReadAllText(Work.Out_('t')).Contains('distro'));
  // The contents, and then only the mode
  TFile.WriteAllText(Work.Out_('a'), 'two'#10);
  Work.Settles(Text, 1);
  // Others may not read the file, so what was in it does not show either
  Assert(not Work.Log.Contains('two'), Work.Log);
  TFile.SetPermissions(Work.Out_('a'), [TFilePermission.fpOwnerRead]);
  Work.Settles(Text, 1);
  // Nothing half done stays
  Assert(Length(TDirectory.GetFiles(Work.Out_(''))) = 2);
end;

[Test]
procedure KeepsTheModeThatNobodyAskedToChange;
begin
  var Work := TWork.Create;
  TFile.WriteAllText(Work.Out_('a'), 'old');
  TFile.SetPermissions(
    Work.Out_('a'),
    [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerExecute]
  );
  Work.Settles('[[step]]'#10'file = "OUT/a"'#10'content = "new"', 1);
  Assert(
    TFile.GetPermissions(Work.Out_('a')) =
        [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerExecute]
  );
end;

[Test]
procedure DoesNotFollowLinksWithFiles;
begin
  var Work := TWork.Create;
  TFile.WriteAllText(Work.Out_('real'), 'old');
  TFile.CreateSymLink(Work.Out_('a'), 'real');
  var Summary := Work.Run('[[step]]'#10'file = "OUT/a"'#10'content = "new"');
  Assert(Summary.Failed and Work.Log.Contains('is a symbolic link to `real`'), Work.Log);
  Assert(TFile.ReadAllText(Work.Out_('real')) = 'old');
end;

[Test]
procedure WritesBlocks;
begin
  var Work := TWork.Create;
  TFile.WriteAllText(Work.Out_('a'), 'first'#10'last');
  var Block := '[[step]]'#10'block = "OUT/a"'#10'name = "n"'#10;
  Work.Settles(Block + 'content = "x"', 1);
  Assert(
    TFile.ReadAllText(Work.Out_('a')) =
        'first'#10'last'#10'# BEGIN puyrig: n'#10'x'#10'# END puyrig: n'#10
  );
  TFile.AppendAllText(Work.Out_('a'), 'later'#10);
  Work.Settles(Block + 'content = "y\nz\n"', 1);
  Assert(
    TFile.ReadAllText(Work.Out_('a')) =
        'first'#10'last'#10'# BEGIN puyrig: n'#10'y'#10'z'#10'# END puyrig: n'#10'later'#10
  );
  Work.Settles(Block + 'state = "absent"', 1);
  Assert(TFile.ReadAllText(Work.Out_('a')) = 'first'#10'last'#10'later'#10);
  // Not to be repaired by a guess
  TFile.WriteAllText(Work.Out_('a'), '# BEGIN puyrig: n'#10'x'#10'mine'#10);
  Assert(Work.Run(Block + 'content = "y"').Failed);
  Assert(TFile.ReadAllText(Work.Out_('a')).EndsWith('mine'#10));
end;

[Test]
procedure CopiesDirectories;
begin
  var Work := TWork.Create;
  Work.Write('site/index.html', 'hi');
  Work.Write('site/deep/er/x', 'x');
  Work.Write('site/run.sh', '#!/bin/sh');
  TFile.SetPermissions(
    TPath.Combine(Work.Path, 'site/run.sh'),
    [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerExecute]
  );
  TFile.CreateSymLink(TPath.Combine(Work.Path, 'site/link'), 'deep/er');
  var Text := '[[step]]'#10'directory = "OUT/new/site"'#10'source = "site"'#10'mode = "0750"';
  Work.Settles(Text, 1);
  Assert(TFile.ReadAllText(Work.Out_('new/site/link/x')) = 'x');
  Assert(TFilePermission.fpOtherExecute in TFile.GetPermissions(Work.Out_('new/site/run.sh')));
  Assert(not (TFilePermission.fpOtherRead in TFile.GetPermissions(Work.Out_('new/site'))));
  TFile.WriteAllText(Work.Out_('new/site/deep/er/x'), 'y');
  TFile.WriteAllText(Work.Out_('new/site/other'), 'stays');
  Work.Settles(Text, 1);
  Assert(TFile.Exists(Work.Out_('new/site/other')));

  var Absent := '[[step]]'#10'directory = "OUT/new"'#10'state = "absent"'#10;
  Assert(Work.Run(Absent).Failed and Work.Log.Contains('is not empty'), Work.Log);
  Work.Settles(Absent + 'recursive = true', 1);
  Assert(TFile.Exists(TPath.Combine(Work.Path, 'site/index.html')));
end;

[Test]
procedure MakesLinks;
begin
  var Work := TWork.Create;
  var Text := '[[step]]'#10'link = "OUT/a"'#10'target = "nowhere"';
  Work.Settles(Text, 1);
  Work.Settles(Text.Replace('nowhere', 'elsewhere'), 1);
  Assert(TFile.GetSymLinkTarget(Work.Out_('a')) = 'elsewhere');
  Work.Settles('[[step]]'#10'link = "OUT/a"'#10'state = "absent"', 1);
  TFile.WriteAllText(Work.Out_('a'), 'mine');
  Assert(Work.Run(Text).Failed and (TFile.ReadAllText(Work.Out_('a')) = 'mine'));
end;

[Test]
procedure RunsCommands;
begin
  var Work := TWork.Create;
  Work.Settles(
    '''
    [[step]]
    shell = "cat > a; echo $X >> a; (sleep 20 &)"
    dir = "OUT"
    stdin = "in\n"
    env = { X = "env" }
    creates = "OUT/a"

    [[step]]
    command = ["touch", "OUT/b c"]
    unless = "test -e 'OUT/b c'"

    [[step]]
    shell = "rm a2"
    dir = "OUT"
    only_if = "test -e a2"
    ''',
    2
  );
  Assert(TFile.ReadAllText(Work.Out_('a')) = 'in'#10'env'#10);
  TFile.WriteAllText(Work.Out_('a2'), '');
  Assert(Work.Run('[[step]]'#10'shell = "rm OUT/a2"'#10'only_if = "test -e OUT/a2"').Changed = 1);
  // Each time
  for var I := 1 to 2 do
    Assert(Work.Run('[[step]]'#10'shell = "true"'#10'always = true').Changed = 1);
end;

[Test]
procedure HidesSecrets;
begin
  var Work := TWork.Create;
  Work.Write('secret.txt', 'pa55word'#10);
  var Summary := Work.Run(
    '''
    [secrets]
    a = { file = "secret.txt" }
    b = { command = ["printf", "from-command"] }

    [[step]]
    shell = "cat; echo $P; cat > /dev/null; printf %s $P > OUT/a; echo it is $P; false"
    stdin = { secret = "b" }
    env = { P = { secret = "a" } }
    creates = "OUT/a"
    '''
  );
  Assert(Summary.Failed and (TFile.ReadAllText(Work.Out_('a')) = 'pa55word'));
  Assert(Work.Log.Contains('it is ***') and not Work.Log.Contains('pa55word'), Work.Log);
  Assert(not Work.Log.Contains('from-command'), Work.Log);
end;

function Pack(const Names: TArray<string>; const Text: string): TBytes;
begin
  var Stream := TMemoryStream.Create;
  var Zip := TZCompressionStream.Create(Stream, TZCompressionLevel.zcDefault, 31);
  var Writer := TTarWriter.Create(Zip);
  for var Name in Names do
    Writer.Add(TEncoding.UTF8.GetBytes(Text), Name);
  Writer.Close;
  Zip.Close;
  SetLength(Result, Stream.Size);
  Stream.Position := 0;
  Stream.ReadBuffer(Result, Length(Result));
end;

[Test]
procedure Downloads;
begin
  var Work := TWork.Create;
  var Body: TBytes := TEncoding.UTF8.GetBytes('one');
  var Requests := 0;
  var Server := THttpServer.Create(
    function(const Request: THttpServerRequest): THttpServerResponse
    begin
      Inc(Requests);
      if Request.Path = '/none' then
        Result := THttpServerResponse.Text('no', 404)
      else
        Result := THttpServerResponse.Bytes(Body, 'application/octet-stream');
    end
  );
  Server.Listen(TIPEndPoint.Parse('127.0.0.1:0'));
  var Serving := TTask.Detached(
    procedure
    begin
      Server.Run;
    end
  );
  try
    var Url := Format('url = "http://127.0.0.1:%d/x"'#10, [Server.LocalEndPoints[0].Port]);
    var Hash := 'sha256 = "' + HashOf(Body) + '"'#10;
    var Step := '[[step]]'#10'download = "OUT/a"'#10 + Url;
    Work.Settles(Step + Hash + 'mode = "0755"', 1);
    Assert((TFile.ReadAllText(Work.Out_('a')) = 'one') and (Requests = 1));
    // Only the mode: not again
    Work.Settles(Step + Hash + 'mode = "0700"', 1);
    Assert(Requests = 1);
    // A new version comes with a new hash. With the wrong one the old file stays
    Body := TEncoding.UTF8.GetBytes('two');
    Assert(Work.Run(Step + 'sha256 = "' + StringOfChar('0', 64) + '"').Failed);
    Assert(Work.Log.Contains('is not the one in the project'), Work.Log);
    Assert(TFile.ReadAllText(Work.Out_('a')) = 'one');
    Work.Settles(Step + 'sha256 = "' + HashOf(Body) + '"', 1);
    Assert(TFile.ReadAllText(Work.Out_('a')) = 'two');
    // Nothing is left of one that fails
    var Missing := Step.Replace('/x"', '/none"').Replace('OUT/a', 'OUT/b') + 'unpinned = true';
    Assert(Work.Run(Missing).Failed and Work.Log.Contains('404'), Work.Log);
    Assert(Length(TDirectory.GetFiles(Work.Out_(''))) = 1);

    Body := Pack(['./tool-1/bin/tool', 'tool-1/README'], 'v1');
    var Member := '[[step]]'#10'download = "OUT/tool"'#10 + Url + 'extract = "tool-1/bin/tool"'#10;
    Work.Settles(Member + 'sha256 = "' + HashOf(Body) + '"', 1);
    Assert(TFile.ReadAllText(Work.Out_('tool')) = 'v1');
    TFile.WriteAllText(Work.Out_('tool'), 'by hand');
    Work.Settles(Member + 'sha256 = "' + HashOf(Body) + '"', 1);
    Assert(TFile.ReadAllText(Work.Out_('tool')) = 'v1');
    Assert(
      Work.Run(
        Member.Replace('bin/tool', 'nope').Replace('OUT/tool', 'OUT/t') + 'unpinned = true'
      ).Failed
    );
    Assert(Work.Log.Contains('it starts with tool-1/bin/tool'), Work.Log);

    var All := '[[step]]'#10'download = "OUT/all"'#10 + Url + 'unpack = true'#10'strip = "1"'#10;
    Work.Settles(All + 'sha256 = "' + HashOf(Body) + '"', 1);
    Assert(TFile.ReadAllText(Work.Out_('all/bin/tool')) = 'v1');
    Body := Pack(['tool-2/bin/tool'], 'v2');
    Work.Settles(All + 'sha256 = "' + HashOf(Body) + '"', 1);
    Assert(TFile.ReadAllText(Work.Out_('all/bin/tool')) = 'v2');
    Assert(not TFile.Exists(Work.Out_('all/README')));
    Assert(Length(TDirectory.GetFileSystemEntries(Work.Out_(''))) = 3);
  finally
    Server.Shutdown;
    Serving.Wait;
  end;
end;

[Test]
procedure StopsAtWhatFails;
begin
  var Work := TWork.Create;
  // The script stops at the line that fails, and so do the steps
  var Summary := Work.Run(
    '''
    [[step]]
    shell = """
    echo why
    false
    touch OUT/a"""
    creates = "OUT/a"

    [[step]]
    file = "OUT/b"
    content = ""
    '''
  );
  Assert(Summary.Failed and (Summary.Changed = 0), Work.Log);
  Assert(Work.Log.Contains('exit code 1') and Work.Log.Contains('why'), Work.Log);
  Assert(not TFile.Exists(Work.Out_('a')) and not TFile.Exists(Work.Out_('b')));
end;

[Test]
procedure FindsStepsThatWouldNeverSettle;
begin
  var Work := TWork.Create;
  // The condition does not fit the command
  Assert(Work.Run('[[step]]'#10'shell = "true"'#10'unless = "false"').Failed);
  Assert(Work.Log.Contains('is not as it should be'), Work.Log);
  // A later step undoes an earlier one
  var Summary := Work.Run(
    '[[step]]'#10'file = "OUT/a"'#10'content = "x"'#10'[[step]]'#10'shell = "echo y > OUT/a"'#10 +
        'unless = "grep -q y OUT/a"'
  );
  Assert(Summary.Failed and (Summary.Undone = 1), Work.Log);
end;

[Test]
procedure PlansWhatIsNotKnownYet;
begin
  var Work := TWork.Create;
  var Text := '''
    [[step]]
    directory = "OUT/new"

    [[step]]
    shell = "touch b"
    dir = "OUT/new"
    unless = "test -e b"
    ''';
  var Summary := Work.Run(Text, TMode.Plan);
  Assert(not Summary.Failed and (Summary.Changed = 1) and (Summary.Open = 1), Work.Log);
  Work.Settles(Text, 2);
end;

[Test]
procedure RunsAsAnotherUser;
begin
  var Work := TWork.Create;
  if GetCurrentUser.UserId <> 0 then
    Skip('only as root');
  Work.Settles(
    '''
    [[step]]
    directory = "OUT/mine"
    owner = "nobody"
    group = "nogroup"

    [[step]]
    shell = "id -un > OUT/mine/a; echo $USER >> OUT/mine/a"
    creates = "OUT/mine/a"
    run_as = "nobody"
    ''',
    2
  );
  Assert(TFile.ReadAllText(Work.Out_('mine/a')) = 'nobody'#10'nobody'#10);
  Assert(Work.Run('[[step]]'#10'file = "OUT/a"'#10'content = ""'#10'owner = "no-such"').Failed);
  Assert(Work.Log.Contains('there is no user `no-such`') and not TFile.Exists(Work.Out_('a')));
end;

end.
