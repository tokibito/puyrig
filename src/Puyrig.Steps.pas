// What all kinds of steps have in common
unit Puyrig.Steps;

interface

uses
  Puyrig.Fields,
  Puyrig.Platform,
  Puyrig.Secrets,
  Puyrig.State,
  System.SysUtils;

type
  // What a step would change
  TDifference = record
    // One short sentence each. None: everything is as it should be
    Changes: TArray<string>;
    // The lines of a file before and after, may be empty
    Diff: string;
  end;

  // The computer to set up, and where the files of the project are on it
  TTarget = class(TRefObject)
  public
    Platform: IPlatform;
    ProjectDirectory: string;
    Secrets: TSecrets;
    // Collects what the steps use, or nil
    Needs: TNeeds;
    State: TState;
    // The lists of packages are from this run
    ListsAreFresh: Boolean;
    // Nobody listens any more: to stop after the present step
    IsAlone: Boolean;
    // The full path of a file of the project
    function FileOf(const Name: string): string;
  end;

  TStep = class abstract(TRefObject)
  public
    FileName: string;
    Line: Integer;
    // Such as `file /etc/motd`
    Title: string;
    // It has a `when`, and so may never be together with another
    IsConditional: Boolean;
    // Not to be the same afterwards: a command that is to run each time
    Always: Boolean;
    // What there is to tell after Apply, besides the changes
    Output: string;
    // Takes the values out of the configuration and tells Fields what is wrong with them
    procedure Read(const Fields: TFields; const Target: TTarget); virtual; abstract;
    // Must not change anything
    function Check(const Target: TTarget): TDifference; virtual; abstract;
    procedure Apply(const Target: TTarget); virtual; abstract;
    // Two steps with the same text here want the same thing to be different. Empty for none
    function Claim: string; virtual;
    // True if this step and Other would undo each other's work each time
    function Fights(const Other: TStep): Boolean; virtual;
  end;

procedure AddChange(var Difference: TDifference; const Text: string);

// A file of the project: has to exist, and to lie inside. Empty if it is wrong, or if its name depends
// on a target that is not known yet
function ProjectFile(const Fields: TFields; const Key: string; const Target: TTarget): string;

// The text of a file of the project with its variables filled in
function ExpandFile(const Fields: TFields; const Name: string; const Data: TBytes): TBytes;

// `content`, or the file at `source`, with the variables filled in for `template = true`
function ReadContent(const Fields: TFields; const Target: TTarget): TBytes;

implementation

uses
  Puyrig.Common,
  System.IOUtils;

function TTarget.FileOf(const Name: string): string;
begin
  Result := TPath.Combine(ProjectDirectory, Name);
end;

function TStep.Claim: string;
begin
  Result := '';
end;

function TStep.Fights(const Other: TStep): Boolean;
begin
  Result := (Claim <> '') and (Claim = Other.Claim);
end;

procedure AddChange(var Difference: TDifference; const Text: string);
begin
  Difference.Changes := Difference.Changes + [Text];
end;

function ProjectFile(const Fields: TFields; const Key: string; const Target: TTarget): string;
begin
  Result := '';
  var Name := Fields.Needed(Key).Replace('\', '/');
  if (Name = '') or Fields.IsOpen(Key) then
    Exit;
  // Only what is inside can be sent to a target
  if TPath.IsPathRooted(Name) or Contains(Name.Split(['/']), '..') then
    Fields.Wrong(Key, 'the file has to be in the directory of the project, without `..`')
  else if Fields.Scope.MayBeMade and not TFile.Exists(Target.FileOf(Name)) and
      not TDirectory.Exists(Target.FileOf(Name)) then
    // It is looked for again when [[local]] has run
    Exit
  else if not TFile.Exists(Target.FileOf(Name)) and not TDirectory.Exists(Target.FileOf(Name)) then
    Fields.Wrong(Key, 'there is no `' + Name + '` in the directory of the project')
  else
  begin
    Fields.Scope.Needs.AddFile(Name);
    Result := Name;
  end;
end;

function ExpandFile(const Fields: TFields; const Name: string; const Data: TBytes): TBytes;
begin
  Result := nil;
  var Lines: TArray<string>;
  try
    Lines := TEncoding.UTF8Strict.GetString(Data).Split([#10]);
  except
    on E: EEncodingError do
    begin
      Fields.Wrong('template', '`' + Name + '` is not a text in UTF-8');
      Exit;
    end;
  end;
  for var I := 0 to High(Lines) do
    try
      var UsesFacts := False;
      Lines[I] := Fields.Scope.Expand(Lines[I], UsesFacts);
    except
      on E: EPuyrig do
        Fields.Problems.Add(Name, I + 1, E.Message);
    end;
  Result := TEncoding.UTF8.GetBytes(string.Join(#10, Lines));
end;

function ReadContent(const Fields: TFields; const Target: TTarget): TBytes;
begin
  Result := nil;
  var IsTemplate := Fields.Flag('template');
  if Fields.Has('content') = Fields.Has('source') then
  begin
    Fields.Wrong('', 'write either `content` or `source`');
    Exit;
  end;
  if Fields.Has('content') then
  begin
    if Fields.Has('template') then
      Fields.Wrong('template', 'only for `source`; `content` always has its variables filled in');
    Exit(TEncoding.UTF8.GetBytes(Fields.Text('content')));
  end;
  var Name := ProjectFile(Fields, 'source', Target);
  if Name = '' then
    Exit;
  if TDirectory.Exists(Target.FileOf(Name)) then
  begin
    Fields.Wrong('source', '`' + Name + '` is a directory; use a step with `directory`');
    Exit;
  end;
  Result := TFile.ReadAllBytes(Target.FileOf(Name));
  if IsTemplate then
    Result := ExpandFile(Fields, Name, Result);
end;

end.
