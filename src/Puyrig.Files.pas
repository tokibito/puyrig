// Steps for files: file, block, directory and link
unit Puyrig.Files;

interface

uses
  Puyrig.Fields,
  Puyrig.Steps,
  System.SysUtils;

type
  // Who may do what with a file. What the configuration leaves out stays as it is
  TAccess = record
    Owner: string;
    Group: string;
    HasMode: Boolean;
    Mode: TFilePermissions;
  end;

  TFileStep = class(TStep)
  private
    FPath: string;
    FIsAbsent: Boolean;
    FContent: TBytes;
    FAccess: TAccess;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  // A few lines in a file that others write, too
  TBlockStep = class(TStep)
  private
    FPath: string;
    FName: string;
    FComment: string;
    FIsAbsent: Boolean;
    FContent: string;
    function Changed(const Text: string): string;
  public
    function Fights(const Other: TStep): Boolean; override;
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  // An entry of a directory of the project
  TTreeItem = record
    // Below the directory, with `/`
    Name: string;
    IsDirectory: Boolean;
    IsProgram: Boolean;
    // Of a symbolic link, empty for others
    LinkTarget: string;
  end;

  TDirectoryStep = class(TStep)
  private
    FPath: string;
    FIsAbsent: Boolean;
    FIsRecursive: Boolean;
    FSource: string;
    FAccess: TAccess;
    function Items(const Target: TTarget): TArray<TTreeItem>;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  TLinkStep = class(TStep)
  private
    FPath: string;
    FTarget: string;
    FIsAbsent: Boolean;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  TWhat = (Nothing, AFile, ADirectory, ALink, Another);

const
  // 0644
  PlainFile: TFilePermissions = [
    TFilePermission.fpOwnerRead,
    TFilePermission.fpOwnerWrite,
    TFilePermission.fpGroupRead,
    TFilePermission.fpOtherRead
  ];
  // To add to it for programs and directories: 0755
  Executable: TFilePermissions = [
    TFilePermission.fpOwnerExecute,
    TFilePermission.fpGroupExecute,
    TFilePermission.fpOtherExecute
  ];
  // 0600
  OwnerOnly: TFilePermissions = [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerWrite];

function TryParseMode(const Text: string; out Mode: TFilePermissions): Boolean;
function ModeText(const Mode: TFilePermissions): string;

// `owner`, `group` and `mode`
function ReadAccess(const Fields: TFields): TAccess;
// For items that make no sense together with others that are there
procedure RefuseKeys(const Fields: TFields; const Keys: TArray<string>; const Why: string);
procedure CompareAccess(
  const Path: string;
  const Access: TAccess;
  const Target: TTarget;
  var Difference: TDifference
);
procedure SetAccess(const Path: string; const Access: TAccess; const Target: TTarget);

// Path and all that is in it, only the owner and the group
procedure SetOwnerOfAll(const Path: string; const Access: TAccess; const Target: TTarget);

// Of a link itself, not of what it leads to
function WhatIsAt(const Path: string): TWhat;
// Raises unless a file is at Path, or nothing
function IsFileAt(const Path: string): Boolean;

// A name for a new file in the same directory, to be renamed to Path when it is complete
function TemporaryNextTo(const Path: string): string;
// In one step, so that nobody sees half of it, and nothing is left when it fails. What Access leaves out
// is as before, or 0644 and the present user for a new file
procedure ReplaceFile(
  const Path: string;
  const Content: TBytes;
  const Access: TAccess;
  const Target: TTarget
);
// The same for a complete file at Temporary, which has a name of TemporaryNextTo
procedure PutInPlace(
  const Temporary, Path: string;
  const Access: TAccess;
  const Target: TTarget
);
procedure ReplaceLink(const Path, LinkTarget: string);
// With all that are missing above it, 0755
procedure MakeDirectories(const Path: string);

// What would change if Path had this content and access. Nothing if Path is so
procedure CompareFile(
  const Path: string;
  const Content: TBytes;
  const Access: TAccess;
  const Target: TTarget;
  var Difference: TDifference
);

implementation

uses
  Puy.Crypto,
  Puyrig.Common,
  Puyrig.Diff,
  Puyrig.Platform,
  System.Classes,
  System.IOUtils,
  System.RegularExpressions;

const
  // In the order of the bits of Unix
  Bits: TArray<TFilePermission> = [
    TFilePermission.fpOtherExecute,
    TFilePermission.fpOtherWrite,
    TFilePermission.fpOtherRead,
    TFilePermission.fpGroupExecute,
    TFilePermission.fpGroupWrite,
    TFilePermission.fpGroupRead,
    TFilePermission.fpOwnerExecute,
    TFilePermission.fpOwnerWrite,
    TFilePermission.fpOwnerRead,
    TFilePermission.fpSticky,
    TFilePermission.fpSetGroupId,
    TFilePermission.fpSetUserId
  ];
  LongestShown = 256 * 1024;

{ Access }

function TryParseMode(const Text: string; out Mode: TFilePermissions): Boolean;
begin
  Mode := [];
  Result := TRegEx.IsMatch(Text, '^[0-7]{3,4}$');
  if not Result then
    Exit;
  var Number := 0;
  for var C in Text do
    Number := Number * 8 + Ord(C) - Ord('0');
  for var I := 0 to High(Bits) do
    if (Number shr I) and 1 = 1 then
      Include(Mode, Bits[I]);
end;

function ModeText(const Mode: TFilePermissions): string;
begin
  var Number := 0;
  for var I := 0 to High(Bits) do
    if Bits[I] in Mode then
      Number := Number or (1 shl I);
  Result := '';
  for var I := 3 downto 0 do
    Result := Result + ((Number shr (3 * I)) and 7).ToString;
end;

function ReadAccess(const Fields: TFields): TAccess;
begin
  Result := Default(TAccess);
  Result.Owner := Fields.Text('owner');
  Result.Group := Fields.Text('group');
  if Fields.Has('mode') then
  begin
    var Text := Fields.Text('mode');
    Result.HasMode := TryParseMode(Text, Result.Mode);
    if not Result.HasMode and (Text <> '') and not Fields.IsOpen('mode') then
      Fields.Wrong('mode', '"' + Text + '" is not a mode; write it like "0644"');
  end;
end;

procedure RefuseKeys(const Fields: TFields; const Keys: TArray<string>; const Why: string);
begin
  for var Key in Keys do
    if Fields.Has(Key) then
      Fields.Wrong(Key, Why);
end;

// -1 for one that the configuration leaves out. Name is known afterwards to exist, unless IsMissing
procedure FindOwner(
  const Access: TAccess;
  const Platform: IPlatform;
  out UserId, GroupId: Int64;
  out Missing: string
);
begin
  UserId := -1;
  GroupId := -1;
  Missing := '';
  if (Access.Owner <> '') and not Platform.FindUser(Access.Owner, UserId) then
    Missing := 'there is no user `' + Access.Owner + '`';
  if (Access.Group <> '') and not Platform.FindGroup(Access.Group, GroupId) then
    Missing := 'there is no group `' + Access.Group + '`';
end;

procedure CompareAccess(
  const Path: string;
  const Access: TAccess;
  const Target: TTarget;
  var Difference: TDifference
);
begin
  var Info := TFile.GetInfo(Path);
  var UserId, GroupId: Int64;
  var Missing: string;
  FindOwner(Access, Target.Platform, UserId, GroupId, Missing);
  if Missing <> '' then
    raise EPuyrig.Create(Missing);
  if (UserId >= 0) and (UserId <> Info.UserId) then
    AddChange(Difference, Format('owner: %d becomes %s', [Info.UserId, Access.Owner]));
  if (GroupId >= 0) and (GroupId <> Info.GroupId) then
    AddChange(Difference, Format('group: %d becomes %s', [Info.GroupId, Access.Group]));
  if Access.HasMode and (Info.Permissions <> Access.Mode) then
    AddChange(
      Difference,
      Format('mode: %s becomes %s', [ModeText(Info.Permissions), ModeText(Access.Mode)])
    );
end;

procedure SetOwnerOfAll(const Path: string; const Access: TAccess; const Target: TTarget);
begin
  var UserId, GroupId: Int64;
  var Missing: string;
  FindOwner(Access, Target.Platform, UserId, GroupId, Missing);
  if Missing <> '' then
    raise EPuyrig.Create(Missing);
  for var Entry in [Path] + TDirectory.GetFileSystemEntries(Path, TSearchOption.soAllDirectories) do
  begin
    var Info := TFile.GetInfo(Entry, False);
    TFile.SetOwner(Entry, UserId, GroupId, False);
    if Info.Kind <> TFileKind.fkSymLink then
      TFile.SetPermissions(Entry, Info.Permissions);
  end;
end;

procedure SetAccess(const Path: string; const Access: TAccess; const Target: TTarget);
begin
  var UserId, GroupId: Int64;
  var Missing: string;
  FindOwner(Access, Target.Platform, UserId, GroupId, Missing);
  if Missing <> '' then
    raise EPuyrig.Create(Missing);
  var Mode := TFile.GetPermissions(Path);
  if Access.HasMode then
    Mode := Access.Mode;
  if (UserId >= 0) or (GroupId >= 0) then
    TFile.SetOwner(Path, UserId, GroupId);
  // Afterwards: a new owner takes the setuid bit away
  TFile.SetPermissions(Path, Mode);
end;

{ Files }

function WhatIsAt(const Path: string): TWhat;
begin
  if not TFile.Exists(Path, False) and not TDirectory.Exists(Path, False) then
    Exit(TWhat.Nothing);
  case TFile.GetInfo(Path, False).Kind of
    TFileKind.fkFile: Result := TWhat.AFile;
    TFileKind.fkDirectory: Result := TWhat.ADirectory;
    TFileKind.fkSymLink: Result := TWhat.ALink;
  else
    Result := TWhat.Another;
  end;
end;

function IsFileAt(const Path: string): Boolean;
begin
  Result := False;
  case WhatIsAt(Path) of
    TWhat.AFile: Result := True;
    TWhat.ADirectory: raise EPuyrig.Create('`' + Path + '` is a directory, not a file');
    TWhat.ALink:
      raise EPuyrig.Create(
        '`' + Path + '` is a symbolic link to `' + TFile.GetSymLinkTarget(Path) +
            '`; use that path, or remove the link first'
      );
    TWhat.Another: raise EPuyrig.Create('`' + Path + '` is not an ordinary file');
  end;
end;

function TemporaryNextTo(const Path: string): string;
begin
  Result := TPath.Combine(TPath.GetDirectoryName(Path), '.puyrig-' + TCryptoRandom.Token(8));
end;

procedure PutInPlace(
  const Temporary, Path: string;
  const Access: TAccess;
  const Target: TTarget
);
begin
  var Full := Access;
  if TFile.Exists(Path) then
  begin
    var Info := TFile.GetInfo(Path);
    if Full.Owner = '' then
      Full.Owner := Info.UserId.ToString;
    if Full.Group = '' then
      Full.Group := Info.GroupId.ToString;
    if not Full.HasMode then
      Full.Mode := Info.Permissions;
  end
  else if not Full.HasMode then
    Full.Mode := PlainFile;
  Full.HasMode := True;
  SetAccess(Temporary, Full, Target);
  if not RenameFile(Temporary, Path) then
    raise EPuyrig.Create('cannot write `' + Path + '`');
end;

procedure ReplaceFile(
  const Path: string;
  const Content: TBytes;
  const Access: TAccess;
  const Target: TTarget
);
begin
  if not TDirectory.Exists(TPath.GetDirectoryName(Path)) then
    raise EPuyrig.Create(
      'there is no directory `' + TPath.GetDirectoryName(Path) +
          '`; make it with a step with `directory` before this one'
    );
  var Temporary := TemporaryNextTo(Path);
  try
    var Stream := TFile.CreateNew(Temporary, OwnerOnly);
    Stream.WriteBuffer(Content, Length(Content));
    Stream.Close;
    PutInPlace(Temporary, Path, Access, Target);
  except
    if TFile.Exists(Temporary, False) then
      TFile.Delete(Temporary);
    raise;
  end;
end;

function IsText(const Data: TBytes; out Text: string): Boolean;
begin
  Text := '';
  if Length(Data) > LongestShown then
    Exit(False);
  try
    Text := TEncoding.UTF8Strict.GetString(Data);
    Result := not Text.Contains(#0);
  except
    on E: EEncodingError do
      Result := False;
  end;
end;

// What others may not read may be a password, and the output often goes to a log
function MayShow(const Mode: TFilePermissions): Boolean;
begin
  Result := TFilePermission.fpOtherRead in Mode;
end;

function ShowDiff(const Before, After: TBytes): string;
begin
  var Old, New: string;
  if IsText(Before, Old) and IsText(After, New) then
    Result := DiffText(Old, New)
  else
    Result := '';
end;

procedure CompareFile(
  const Path: string;
  const Content: TBytes;
  const Access: TAccess;
  const Target: TTarget;
  var Difference: TDifference
);
begin
  if not IsFileAt(Path) then
  begin
    AddChange(Difference, Format('create it, %d bytes', [Length(Content)]));
    if not Access.HasMode or MayShow(Access.Mode) then
      Difference.Diff := ShowDiff(nil, Content);
    Exit;
  end;
  var Info := TFile.GetInfo(Path);
  // The size first, to spare reading a large file for nothing
  var IsSame := Info.Size = Length(Content);
  var Old: TBytes := nil;
  if IsSame or (Info.Size <= LongestShown) then
    Old := TFile.ReadAllBytes(Path);
  if IsSame then
    IsSame := KeyEquals(Old, Content);
  if not IsSame then
  begin
    AddChange(Difference, 'change its contents');
    if not MayShow(Info.Permissions) or (Access.HasMode and not MayShow(Access.Mode)) then
      Difference.Diff := '(not shown: others may not read this file)'
    else if Info.Size <= LongestShown then
      Difference.Diff := ShowDiff(Old, Content);
  end;
  CompareAccess(Path, Access, Target, Difference);
end;

procedure TFileStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPath := Fields.PathText('file');
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  Title := 'file ' + FPath;
  if FIsAbsent then
  begin
    RefuseKeys(
      Fields,
      ['source', 'content', 'template', 'owner', 'group', 'mode'],
      'not together with state = "absent"'
    );
    Exit;
  end;
  FContent := ReadContent(Fields, Target);
  FAccess := ReadAccess(Fields);
end;

function TFileStep.Claim: string;
begin
  Result := FPath;
end;

function TFileStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if not FIsAbsent then
    CompareFile(FPath, FContent, FAccess, Target, Result)
  else if IsFileAt(FPath) then
    AddChange(Result, 'remove it');
end;

procedure TFileStep.Apply(const Target: TTarget);
begin
  if FIsAbsent then
    TFile.Delete(FPath)
  else
    ReplaceFile(FPath, FContent, FAccess, Target);
end;

{ Blocks }

procedure TBlockStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPath := Fields.PathText('block');
  FName := Fields.Needed('name');
  if FName.Contains(#10) then
    Fields.Wrong('name', 'use a single line');
  Title := 'block ' + FPath + ' (' + FName + ')';
  FComment := '#';
  if Fields.Has('comment') then
    FComment := Fields.Needed('comment');
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
  begin
    RefuseKeys(Fields, ['source', 'content', 'template'], 'not together with state = "absent"');
    Exit;
  end;
  FContent := TEncoding.UTF8.GetString(ReadContent(Fields, Target));
  if (FContent <> '') and not FContent.EndsWith(#10) then
    FContent := FContent + #10;
end;

function TBlockStep.Claim: string;
begin
  Result := FPath + #10 + FName;
end;

// A whole file has no place for blocks of others
function TBlockStep.Fights(const Other: TStep): Boolean;
begin
  Result := inherited Fights(Other) or ((Other is TFileStep) and (Other.Claim = FPath));
end;

// The text with the block in it, or without it for `absent`
function TBlockStep.Changed(const Text: string): string;
begin
  var First := FComment + ' BEGIN puyrig: ' + FName;
  var Last := FComment + ' END puyrig: ' + FName;
  var Before := '';
  var After := '';
  var Starts := 0;
  var Ends := 0;
  var Rest := Text;
  while Rest <> '' do
  begin
    var Size := Rest.IndexOf(#10) + 1;
    if Size = 0 then
      Size := Length(Rest);
    var Line := Rest.Substring(0, Size);
    Rest := Rest.Substring(Size);
    if Line.TrimRight = First then
      Inc(Starts)
    else if Line.TrimRight = Last then
      Inc(Ends)
    else if Starts = 0 then
      Before := Before + Line
    else if Ends > 0 then
      After := After + Line;
    if Ends > Starts then
      Break;
  end;
  if (Starts <> Ends) or (Starts > 1) then
    raise EPuyrig.Create(
      'the lines `' + First + '` and `' + Last +
          '` have to be in the file once each, in this order; ' +
          'correct `' + FPath + '` by hand'
    );
  if FIsAbsent then
    Exit(Before + After);
  if (Starts = 0) and (Before <> '') and not Before.EndsWith(#10) then
    Before := Before + #10;
  Result := Before + First + #10 + FContent + Last + #10 + After;
end;

function TBlockStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if not IsFileAt(FPath) then
  begin
    if FIsAbsent then
      Exit;
    raise EPuyrig.Create('there is no file `' + FPath + '` to put the block in');
  end;
  var Old := '';
  try
    Old := TEncoding.UTF8Strict.GetString(TFile.ReadAllBytes(FPath));
  except
    on E: EEncodingError do
      raise EPuyrig.Create('`' + FPath + '` is not a text in UTF-8');
  end;
  var New := Changed(Old);
  if Old = New then
    Exit;
  AddChange(Result, IfThen(FIsAbsent, 'remove the block', 'write the block'));
  if MayShow(TFile.GetPermissions(FPath)) then
    Result.Diff := DiffText(Old, New)
  else
    Result.Diff := '(not shown: others may not read this file)';
end;

procedure TBlockStep.Apply(const Target: TTarget);
begin
  var Old := TEncoding.UTF8Strict.GetString(TFile.ReadAllBytes(FPath));
  ReplaceFile(FPath, TEncoding.UTF8.GetBytes(Changed(Old)), Default(TAccess), Target);
end;

{ Directories }

procedure TDirectoryStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPath := Fields.PathText('directory');
  Title := 'directory ' + FPath;
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
  begin
    FIsRecursive := Fields.Flag('recursive');
    RefuseKeys(
      Fields,
      ['source', 'owner', 'group', 'mode'],
      'not together with state = "absent"'
    );
    if FPath = '/' then
      Fields.Wrong('directory', 'puyrig does not remove `/`');
    Exit;
  end;
  if Fields.Has('recursive') then
    Fields.Wrong('recursive', 'only together with state = "absent"');
  if Fields.Has('source') then
  begin
    FSource := ProjectFile(Fields, 'source', Target);
    if (FSource <> '') and not TDirectory.Exists(Target.FileOf(FSource)) then
      Fields.Wrong('source', '`' + FSource + '` is not a directory; use a step with `file`');
  end;
  FAccess := ReadAccess(Fields);
end;

function TDirectoryStep.Claim: string;
begin
  Result := FPath;
end;

function IsScript(const Path: string): Boolean;
begin
  var Stream := TFile.OpenRead(Path);
  try
    var Start: TBytes;
    SetLength(Start, 2);
    Result := (Stream.Read(Start, 0, 2) = 2) and (Start[0] = Ord('#')) and (Start[1] = Ord('!'));
  finally
    Stream.Close;
  end;
end;

function TDirectoryStep.Items(const Target: TTarget): TArray<TTreeItem>;
begin
  Result := nil;
  if FSource = '' then
    Exit;
  var Waiting: TArray<string> := [''];
  while Length(Waiting) > 0 do
  begin
    var Directory := Waiting[0];
    Waiting := Waiting[1..];
    for var Path in TDirectory.GetFileSystemEntries(
      TPath.Combine(Target.FileOf(FSource), Directory)
    ) do
    begin
      var Item := Default(TTreeItem);
      Item.Name := IfThen(Directory = '', '', Directory + '/') + TPath.GetFileName(Path);
      var Info := TFile.GetInfo(Path, False);
      case Info.Kind of
        TFileKind.fkDirectory:
        begin
          Item.IsDirectory := True;
          Waiting := Waiting + [Item.Name];
        end;
        TFileKind.fkSymLink: Item.LinkTarget := TFile.GetSymLinkTarget(Path);
        TFileKind.fkFile:
          // Windows has no permissions to copy, but scripts have to work from there, too
          if Info.HasPermissions then
            Item.IsProgram := TFilePermission.fpOwnerExecute in Info.Permissions
          else
            Item.IsProgram := IsScript(Path);
      else
        raise EPuyrig.Create('`' + Path + '` is not a file, a directory or a symbolic link');
      end;
      Result := Result + [Item];
    end;
  end;
end;

function ModeOf(const Item: TTreeItem): TFilePermissions;
begin
  Result := PlainFile;
  if Item.IsDirectory or Item.IsProgram then
    Result := PlainFile + Executable;
end;

function SameFiles(const A, B: string): Boolean;
begin
  if TFile.GetSize(A) <> TFile.GetSize(B) then
    Exit(False);
  var First := TFile.OpenRead(A);
  var Second := TFile.OpenRead(B);
  var Old, New: TBytes;
  SetLength(Old, 65536);
  SetLength(New, 65536);
  Result := True;
  while Result do
  begin
    var Count := First.Read(Old, 0, Length(Old));
    if Count = 0 then
      Break;
    Second.ReadBuffer(New, Count);
    Result := KeyEquals(Old[0..Count - 1], New[0..Count - 1]);
  end;
  First.Close;
  Second.Close;
end;

function TDirectoryStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  var What := WhatIsAt(FPath);
  if FIsAbsent then
  begin
    if What = TWhat.Nothing then
      Exit;
    if What <> TWhat.ADirectory then
      raise EPuyrig.Create('`' + FPath + '` is not a directory');
    if not FIsRecursive and not TDirectory.IsEmpty(FPath) then
      raise EPuyrig.Create(
        '`' + FPath + '` is not empty; add recursive = true to remove it with all that is in it'
      );
    AddChange(Result, IfThen(FIsRecursive, 'remove it with all that is in it', 'remove it'));
    Exit;
  end;
  // A link to a directory will do
  if (What <> TWhat.Nothing) and not TDirectory.Exists(FPath) then
    raise EPuyrig.Create('`' + FPath + '` is not a directory');
  var Files := Items(Target);
  if What = TWhat.Nothing then
  begin
    AddChange(
      Result,
      'create it' + IfThen(FSource <> '', Format(' with what is in %s', [FSource]))
    );
    Exit;
  end;
  CompareAccess(FPath, FAccess, Target, Result);
  var Inner := FAccess;
  Inner.HasMode := True;
  for var Item in Files do
  begin
    var Source := TPath.Combine(Target.FileOf(FSource), Item.Name);
    var Path := FPath + '/' + Item.Name;
    What := WhatIsAt(Path);
    if What = TWhat.Nothing then
    begin
      AddChange(Result, 'create ' + Item.Name);
      Continue;
    end;
    if Item.LinkTarget <> '' then
    begin
      if What <> TWhat.ALink then
        raise EPuyrig.Create('`' + Path + '` is there already, and not a symbolic link');
      if TFile.GetSymLinkTarget(Path) <> Item.LinkTarget then
        AddChange(Result, 'change the link ' + Item.Name);
      Continue;
    end;
    if (Item.IsDirectory and (What <> TWhat.ADirectory)) or
        (not Item.IsDirectory and (What <> TWhat.AFile)) then
      raise EPuyrig.Create(
        '`' + Path + '` is there already, and not ' +
            IfThen(Item.IsDirectory, 'a directory', 'a file')
      );
    if not Item.IsDirectory and not SameFiles(Source, Path) then
      AddChange(Result, 'change ' + Item.Name);
    Inner.Mode := ModeOf(Item);
    var Access := Default(TDifference);
    CompareAccess(Path, Inner, Target, Access);
    for var Change in Access.Changes do
      AddChange(Result, Item.Name + ': ' + Change);
  end;
end;

procedure MakeDirectories(const Path: string);
begin
  if TDirectory.Exists(Path) then
    Exit;
  MakeDirectories(TPath.GetDirectoryName(Path));
  TDirectory.CreateNew(Path, PlainFile + Executable);
end;

procedure ReplaceLink(const Path, LinkTarget: string);
begin
  var Temporary := TemporaryNextTo(Path);
  TFile.CreateSymLink(Temporary, LinkTarget);
  if not RenameFile(Temporary, Path) then
  begin
    TFile.Delete(Temporary);
    raise EPuyrig.Create('cannot write `' + Path + '`');
  end;
end;

procedure TDirectoryStep.Apply(const Target: TTarget);
begin
  if FIsAbsent then
  begin
    TDirectory.Delete(FPath, FIsRecursive);
    Exit;
  end;
  MakeDirectories(FPath);
  SetAccess(FPath, FAccess, Target);
  var Inner := FAccess;
  Inner.HasMode := True;
  // Each directory before what is in it
  for var Item in Items(Target) do
  begin
    var Source := TPath.Combine(Target.FileOf(FSource), Item.Name);
    var Path := FPath + '/' + Item.Name;
    Inner.Mode := ModeOf(Item);
    if Item.LinkTarget <> '' then
    begin
      if (WhatIsAt(Path) = TWhat.Nothing) or (TFile.GetSymLinkTarget(Path) <> Item.LinkTarget) then
        ReplaceLink(Path, Item.LinkTarget);
    end
    else if Item.IsDirectory then
    begin
      MakeDirectories(Path);
      SetAccess(Path, Inner, Target);
    end
    else if (WhatIsAt(Path) = TWhat.AFile) and SameFiles(Source, Path) then
      SetAccess(Path, Inner, Target)
    else
      ReplaceFile(Path, TFile.ReadAllBytes(Source), Inner, Target);
  end;
end;

{ Links }

procedure TLinkStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPath := Fields.PathText('link');
  Title := 'link ' + FPath;
  FIsAbsent := Fields.Choice('state', ['present', 'absent']) = 'absent';
  if FIsAbsent then
    RefuseKeys(Fields, ['target'], 'not together with state = "absent"')
  else
    FTarget := Fields.Needed('target');
end;

function TLinkStep.Claim: string;
begin
  Result := FPath;
end;

function TLinkStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  case WhatIsAt(FPath) of
    TWhat.Nothing:
      if not FIsAbsent then
        AddChange(Result, 'create it, to ' + FTarget);
    TWhat.ALink:
      if FIsAbsent then
        AddChange(Result, 'remove it')
      else if TFile.GetSymLinkTarget(FPath) <> FTarget then
        AddChange(
          Result,
          Format('target: %s becomes %s', [TFile.GetSymLinkTarget(FPath), FTarget])
        );
  else
    raise EPuyrig.Create(
      '`' + FPath + '` is there already, and not a symbolic link; remove it first'
    );
  end;
end;

procedure TLinkStep.Apply(const Target: TTarget);
begin
  if FIsAbsent then
    TFile.Delete(FPath)
  else
    ReplaceLink(FPath, FTarget);
end;

end.
