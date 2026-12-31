// Downloads, and the step `download`
unit Puyrig.Download;

interface

uses
  Puyrig.Fields,
  Puyrig.Files,
  Puyrig.Steps;

type
  TDownloadStep = class(TStep)
  private
    FPath: string;
    FUrl: string;
    FHash: string;
    // A file in the archive, or empty
    FMember: string;
    // The whole archive becomes the directory FPath
    FIsUnpacked: Boolean;
    FStrip: Integer;
    FAccess: TAccess;
    function StateKey: string;
    procedure Unpack(const Archive: string; const Target: TTarget);
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

// Checks `url`, which has to have a hash at HashKey. Hash is in small letters
procedure ReadUrl(const Fields: TFields; const HashKey: string; out Url, Hash: string);
// The SHA-256 of a file, in hex
function HashOfFile(const Path: string): string;
function HashOfText(const Text: string): string;
// Path must not be there yet. Hash is empty for one that is not known. Leaves nothing after a failure
procedure Fetch(const Url, Hash, Path: string);
// A small text
function FetchText(const Url: string): string;

implementation

uses
  Puy.Net.Http,
  Puy.Net.HttpClient,
  Puy.Tar,
  Puyrig.Common,
  System.Classes,
  System.Hash,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils,
  System.ZLib;

const
  BlockSize = 256 * 1024;

procedure ReadUrl(const Fields: TFields; const HashKey: string; out Url, Hash: string);
begin
  Url := Fields.Needed('url');
  if (Url <> '') and not Fields.IsOpen('url') and not TRegEx.IsMatch(Url, '^https?://[^/]') then
    Fields.Wrong('url', 'use an address that starts with https:// or http://');
  Hash := Fields.Text(HashKey).ToLower;
  if (Hash <> '') and not TRegEx.IsMatch(Hash, '^[0-9a-f]{64}$') then
    Fields.Wrong(
      HashKey,
      'a SHA-256 has 64 digits and letters from a to f; `sha256sum FILE` shows it'
    );
end;

function HashOfFile(const Path: string): string;
begin
  Result := THashSHA2.GetHashStringFromFile(Path);
end;

function HashOfText(const Text: string): string;
begin
  Result := THashSHA2.GetHashString(Text);
end;

function NewClient: THTTPClient;
begin
  Result := THTTPClient.Create;
  Result.UserAgent := 'puyrig/' + AppVersion;
end;

procedure Fetch(const Url, Hash, Path: string);
begin
  try
    // The client has to live as long as the body
    var Client := NewClient;
    var Response := Client.OpenStream('GET', Url);
    if Response.StatusCode <> 200 then
      raise EPuyrig.Create(
        Format('%s answered %d %s', [Url, Response.StatusCode, Response.StatusText])
      );
    var Digest := THashSHA2.Create;
    var Stream := TFile.CreateNew(Path, OwnerOnly);
    try
      var Buffer: TBytes;
      SetLength(Buffer, BlockSize);
      while True do
      begin
        var Count := Response.ContentStream.Read(Buffer, 0, BlockSize);
        if Count = 0 then
          Break;
        Digest.Update(Buffer, Count);
        Stream.WriteBuffer(Buffer, Count);
      end;
    finally
      Stream.Close;
    end;
    var Actual := Digest.HashAsString;
    if (Hash <> '') and (Actual <> Hash) then
      raise EPuyrig.Create(
        Format(
          'the SHA-256 of %s is not the one in the project'#10'  project   %s'#10'  download  %s'#10 +
              'If the file was replaced on purpose, look whether it is right and write down the new one.',
          [Url, Hash, Actual]
        )
      );
  except
    on E: Exception do
    begin
      if TFile.Exists(Path, False) then
        TFile.Delete(Path);
      if E is ENetHTTPClientException then
        raise EPuyrig.Create('cannot download ' + Url + ': ' + E.Message);
      raise;
    end;
  end;
end;

function FetchText(const Url: string): string;
begin
  try
    var Response := NewClient.Get(Url);
    if Response.StatusCode <> 200 then
      raise EPuyrig.Create(
        Format('%s answered %d %s', [Url, Response.StatusCode, Response.StatusText])
      );
    Result := Response.ContentAsString;
  except
    on E: ENetHTTPClientException do
      raise EPuyrig.Create('cannot download ' + Url + ': ' + E.Message);
  end;
end;

procedure TDownloadStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FPath := Fields.PathText('download');
  Title := 'download ' + FPath;
  ReadUrl(Fields, 'sha256', FUrl, FHash);
  var IsUnpinned := Fields.Flag('unpinned');
  if IsUnpinned and Fields.Has('sha256') then
    Fields.Wrong('unpinned', 'not together with `sha256`')
  else if not IsUnpinned and not Fields.Has('sha256') then
    Fields.Wrong(
      '',
      '`sha256` is missing; write unpinned = true to do without. The file is then never checked, ' +
          'nor replaced by a newer one'
    );
  FIsUnpacked := Fields.Flag('unpack');
  if Fields.Has('extract') then
  begin
    FMember := Fields.Needed('extract');
    if FIsUnpacked then
      Fields.Wrong('extract', 'either one file with `extract`, or all with `unpack`');
  end;
  if Fields.Has('strip') then
  begin
    var Text := Fields.Text('strip');
    if not FIsUnpacked or not TryStrToInt(Text, FStrip) or (FStrip < 0) then
      Fields.Wrong('strip', 'a number such as "1", together with unpack = true');
  end;
  if FIsUnpacked then
    RefuseKeys(Fields, ['mode'], 'not together with `unpack`: the archive has the modes');
  FAccess := ReadAccess(Fields);
end;

function TDownloadStep.Claim: string;
begin
  Result := FPath;
end;

function TDownloadStep.StateKey: string;
begin
  Result := 'download ' + FPath;
end;

function TDownloadStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if FIsUnpacked then
  begin
    var What := WhatIsAt(FPath);
    if What = TWhat.Nothing then
      AddChange(Result, 'unpack ' + FUrl)
    else if What <> TWhat.ADirectory then
      raise EPuyrig.Create('`' + FPath + '` is not a directory')
    else if (FHash <> '') and (Target.State.Get(StateKey) <> FHash) then
      AddChange(Result, 'replace the directory by what is in ' + FUrl);
    Exit;
  end;
  if not IsFileAt(FPath) then
  begin
    AddChange(Result, 'download ' + FUrl);
    Exit;
  end;
  if FHash <> '' then
  begin
    var Wanted := FHash;
    if FMember <> '' then
    begin
      // The hash in the project is of the archive. The state has it with that of the file it held
      var Known := Target.State.Get(StateKey).Split([' ']);
      Wanted := '';
      if (Length(Known) = 3) and (Known[0] = FHash) and (Known[1] = HashOfText(FMember)) then
        Wanted := Known[2];
    end;
    if HashOfFile(FPath) <> Wanted then
      AddChange(Result, 'replace it by ' + FUrl);
  end;
  CompareAccess(FPath, FAccess, Target, Result);
end;

// The files of a tar archive, packed with gzip or not
function OpenArchive(const Path: string): TTarReader;
begin
  var Stream := TFile.OpenRead(Path);
  var Start: TBytes;
  SetLength(Start, 6);
  var Count := Stream.Read(Start, 0, 6);
  Stream.Position := 0;
  if (Count >= 2) and (Start[0] = $1F) and (Start[1] = $8B) then
    // 15 bits, and 16 for the header of gzip
    Exit(TTarReader.Create(TZDecompressionStream.Create(Stream, 31)));
  if ((Count >= 2) and (Start[0] = Ord('P')) and (Start[1] = Ord('K'))) or
      ((Count >= 3) and (Start[0] = Ord('B')) and (Start[1] = Ord('Z')) and
      (Start[2] = Ord('h'))) or
      ((Count >= 2) and (Start[0] = $FD) and (Start[1] = Ord('7'))) or
      ((Count >= 2) and (Start[0] = $28) and (Start[1] = $B5)) then
    raise EPuyrig.Create(
      'puyrig can only unpack .tar and .tar.gz; for others, download the file and unpack it with `shell`'
    );
  Result := TTarReader.Create(Stream);
end;

function PlainName(const Name: string): string;
begin
  Result := Name;
  while Result.StartsWith('./') do
    Result := Result.Substring(2);
  Result := Result.TrimRight(['/']);
end;

procedure TakeOut(const Archive, Member, Path: string);
begin
  var Reader := OpenArchive(Archive);
  var Names: TArray<string> := nil;
  while Reader.Next do
  begin
    if PlainName(Reader.Entry.Name) = PlainName(Member) then
    begin
      if Reader.Entry.Kind <> TTarEntryKind.RegularFile then
        raise EPuyrig.Create('`' + Member + '` in the archive is not an ordinary file');
      var Stream := TFile.CreateNew(Path, OwnerOnly);
      var Buffer: TBytes;
      SetLength(Buffer, BlockSize);
      while True do
      begin
        var Count := Reader.Content.Read(Buffer, 0, BlockSize);
        if Count = 0 then
          Break;
        Stream.WriteBuffer(Buffer, Count);
      end;
      Stream.Close;
      Exit;
    end;
    if (Length(Names) < 10) and (Reader.Entry.Kind = TTarEntryKind.RegularFile) then
      Names := Names + [PlainName(Reader.Entry.Name)];
  end;
  raise EPuyrig.Create(
    'there is no `' + Member + '` in the archive; it starts with ' + string.Join(', ', Names)
  );
end;

procedure TDownloadStep.Unpack(const Archive: string; const Target: TTarget);
begin
  var New := TemporaryNextTo(FPath);
  var Old := TemporaryNextTo(FPath);
  var Strip := FStrip;
  try
    TDirectory.CreateNew(New, PlainFile + Executable);
    OpenArchive(Archive).ExtractAll(
      New,
      [],
      function(var Entry: TTarEntry): Boolean
      begin
        var Parts := PlainName(Entry.Name).Split(['/']);
        Result := Length(Parts) > Strip;
        if not Result then
          Exit;
        Entry.Name := string.Join('/', Parts[Strip..]);
        if Entry.Kind = TTarEntryKind.HardLink then
          Entry.LinkTarget := string.Join('/', PlainName(Entry.LinkTarget).Split(['/'])[Strip..]);
      end
    );
    if TDirectory.IsEmpty(New) then
      raise EPuyrig.Create('nothing is left of the archive with this `strip`');
    if (FAccess.Owner <> '') or (FAccess.Group <> '') then
      SetOwnerOfAll(New, FAccess, Target);
    // Not in one step, but there is no moment with half of the files
    if WhatIsAt(FPath) = TWhat.ADirectory then
      if not RenameFile(FPath, Old) then
        raise EPuyrig.Create('cannot replace `' + FPath + '`');
    if not RenameFile(New, FPath) then
    begin
      if WhatIsAt(Old) = TWhat.ADirectory then
        RenameFile(Old, FPath);
      raise EPuyrig.Create('cannot write `' + FPath + '`');
    end;
  finally
    for var Path in [New, Old] do
      if TDirectory.Exists(Path, False) then
        TDirectory.Delete(Path, True);
  end;
end;

procedure TDownloadStep.Apply(const Target: TTarget);
begin
  if not TDirectory.Exists(TPath.GetDirectoryName(FPath)) then
    raise EPuyrig.Create(
      'there is no directory `' + TPath.GetDirectoryName(FPath) +
          '`; make it with a step with `directory` before this one'
    );
  // Only the owner or the mode may be wrong
  if not FIsUnpacked and IsFileAt(FPath) then
  begin
    var Access := Default(TDifference);
    CompareAccess(FPath, FAccess, Target, Access);
    if Length(Check(Target).Changes) = Length(Access.Changes) then
    begin
      SetAccess(FPath, FAccess, Target);
      Exit;
    end;
  end;
  var Download := TemporaryNextTo(FPath);
  var Extracted := TemporaryNextTo(FPath);
  try
    Fetch(FUrl, FHash, Download);
    if FIsUnpacked then
    begin
      Unpack(Download, Target);
      if FHash <> '' then
        Target.State.Put(StateKey, FHash);
    end
    else if FMember <> '' then
    begin
      TakeOut(Download, FMember, Extracted);
      var Hash := HashOfFile(Extracted);
      PutInPlace(Extracted, FPath, FAccess, Target);
      if FHash <> '' then
        Target.State.Put(StateKey, FHash + ' ' + HashOfText(FMember) + ' ' + Hash);
    end
    else
      PutInPlace(Download, FPath, FAccess, Target);
  finally
    for var Path in [Download, Extracted] do
      if TFile.Exists(Path, False) then
        TFile.Delete(Path);
  end;
end;

end.
