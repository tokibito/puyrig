// The time zone and the language of the system
unit Puyrig.Regional;

interface

uses
  Puyrig.Fields,
  Puyrig.Steps;

type
  TTimezoneStep = class(TStep)
  private
    FZone: string;
  public
    procedure Read(const Fields: TFields; const Target: TTarget); override;
    function Check(const Target: TTarget): TDifference; override;
    procedure Apply(const Target: TTarget); override;
    function Claim: string; override;
  end;

  TLocaleStep = class(TStep)
  private
    FLocale: string;
    function IsMade: Boolean;
    function IsChosen: Boolean;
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
  Zones = '/usr/share/zoneinfo/';
  LocalTime = '/etc/localtime';
  // For programs that do not look at the link
  ZoneFile = '/etc/timezone';
  LocaleList = '/etc/locale.gen';
  LocaleFile = '/etc/default/locale';

procedure TTimezoneStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FZone := Fields.Needed('timezone');
  Title := 'timezone ' + FZone;
  if (FZone <> '') and not Fields.IsOpen('timezone') and
      not TRegEx.IsMatch(FZone, '^[A-Za-z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)*$') then
    Fields.Wrong('timezone', 'write it like "Asia/Tokyo" or "UTC"');
end;

function TTimezoneStep.Claim: string;
begin
  Result := 'timezone';
end;

function Present(const Path: string): string;
begin
  Result := '';
  if TFile.Exists(Path) then
    Result := TFile.ReadAllText(Path).Trim;
end;

function TTimezoneStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if not TFile.Exists(Zones + FZone) then
  begin
    if not TDirectory.Exists(Zones) then
      raise EPuyrig.Create(
        'there are no time zones; install the package `tzdata` before this step'
      );
    raise EPuyrig.Create('there is no time zone `' + FZone + '`');
  end;
  var Link := '';
  if WhatIsAt(LocalTime) = TWhat.ALink then
    Link := TFile.GetSymLinkTarget(LocalTime);
  // It may be relative
  if not Link.EndsWith('/usr/share/zoneinfo/' + FZone) then
    AddChange(
      Result,
      'time zone: ' + IfThen(Link = '', 'none', TPath.GetFileName(Link)) + ' becomes ' + FZone
    )
  else if TFile.Exists(ZoneFile) and (Present(ZoneFile) <> FZone) then
    AddChange(Result, 'correct ' + ZoneFile);
end;

procedure TTimezoneStep.Apply(const Target: TTarget);
begin
  ReplaceLink(LocalTime, Zones + FZone);
  if TFile.Exists(ZoneFile) then
    ReplaceFile(ZoneFile, TEncoding.UTF8.GetBytes(FZone + #10), Default(TAccess), Target);
end;

procedure TLocaleStep.Read(const Fields: TFields; const Target: TTarget);
begin
  FLocale := Fields.Needed('locale');
  Title := 'locale ' + FLocale;
  if (FLocale <> '') and not Fields.IsOpen('locale') and
      not TRegEx.IsMatch(FLocale, '^([a-z]{2,3}_[A-Z]{2}|C)\.UTF-8$') then
    Fields.Wrong('locale', 'write it like "ja_JP.UTF-8"');
end;

function TLocaleStep.Claim: string;
begin
  Result := 'locale';
end;

function TLocaleStep.IsMade: Boolean;
begin
  // It shows `ja_JP.utf8`
  Result := Contains(
    Ask('locale', ['-a']).ToLower.Replace('-', '').Split([#10]),
    FLocale.ToLower.Replace('-', '')
  );
end;

function TLocaleStep.IsChosen: Boolean;
begin
  Result := False;
  for var Line in Present(LocaleFile).Split([#10]) do
    if Line.Trim.Replace('"', '') = 'LANG=' + FLocale then
      Result := True;
end;

function TLocaleStep.Check(const Target: TTarget): TDifference;
begin
  Result := Default(TDifference);
  if not IsMade then
    AddChange(Result, 'make the locale');
  if not IsChosen then
    AddChange(Result, 'use it for the system');
end;

procedure TLocaleStep.Apply(const Target: TTarget);
begin
  if not TFile.Exists('/usr/sbin/locale-gen') or not TFile.Exists('/usr/sbin/update-locale') then
    raise EPuyrig.Create('install the package `locales` before this step');
  if not IsMade then
  begin
    var Line := FLocale + ' UTF-8';
    var Text := '';
    if TFile.Exists(LocaleList) then
      Text := TFile.ReadAllText(LocaleList);
    if not Contains(Text.Split([#10]), Line) then
    begin
      if (Text <> '') and not Text.EndsWith(#10) then
        Text := Text + #10;
      ReplaceFile(LocaleList, TEncoding.UTF8.GetBytes(Text + Line + #10), Default(TAccess), Target);
    end;
    Tell('locale-gen', []);
  end;
  Tell('update-locale', ['LANG=' + FLocale]);
end;

end.
