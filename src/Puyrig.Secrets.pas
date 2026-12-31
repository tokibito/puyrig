// Passwords and the like: where they come from, and that they do not show
unit Puyrig.Secrets;

interface

uses
  Puy.Tasks;

type
  TSecretSource = (Environment, File_, Command, Prompt);

  TSecret = record
    Name: string;
    Source: TSecretSource;
    // The name of a variable, a path in the project, or the text to ask with
    Place: string;
    Arguments: TArray<string>;
  end;

  TSecrets = class(TRefObject)
  private
    FSecrets: TArray<TSecret>;
    FNames: TArray<string>;
    FValues: TArray<string>;
    FDirectory: string;
    FTurn: TMutex;
    function KeyOf(const Name, Host: string): string;
  public
    constructor Create(const ProjectDirectory: string);
    // Replaces one of the same name
    procedure Add(const Secret: TSecret);
    function Names: TArray<string>;
    // Fetches it the first time. Raises EPuyrig if that fails, or if it is empty. Host is for a command
    // with `{{host}}`, which runs once for each host
    function Value(const Name: string; const Host: string = ''): string;
    // One that somebody else has fetched
    procedure Give(const Name, Value: string);
    // Text with `***` for all that has been fetched. Cannot find what a program has encoded
    function Hide(const Text: string): string;
  end;

implementation

uses
  Puy.Process,
  Puyrig.Common,
  Puyrig.Terminal,
  System.IOUtils,
  System.SysUtils;

const
  HostMark = '{{host}}';

constructor TSecrets.Create(const ProjectDirectory: string);
begin
  FDirectory := ProjectDirectory;
  FTurn := TMutex.Create;
end;

procedure TSecrets.Add(const Secret: TSecret);
begin
  for var I := 0 to High(FSecrets) do
    if FSecrets[I].Name = Secret.Name then
    begin
      FSecrets[I] := Secret;
      Exit;
    end;
  FSecrets := FSecrets + [Secret];
end;

function TSecrets.Names: TArray<string>;
begin
  Result := nil;
  for var Secret in FSecrets do
    Result := Result + [Secret.Name];
end;

function Fetch(const Secret: TSecret; const Directory, Host: string): string;
begin
  Result := '';
  case Secret.Source of
    TSecretSource.Environment: Result := GetEnvironmentVariable(Secret.Place);
    TSecretSource.File_:
    begin
      var Path := TPath.Combine(Directory, Secret.Place);
      if not TFile.Exists(Path) then
        raise EPuyrig.Create(
          'the secret `' + Secret.Name + '`: there is no file `' + Secret.Place + '`'
        );
      Result := TFile.ReadAllText(Path);
    end;
    TSecretSource.Command:
    begin
      // Its standard error is the terminal, where a password manager may ask something
      var Arguments: TArray<string> := nil;
      for var Argument in Secret.Arguments do
        Arguments := Arguments + [Argument.Replace(HostMark, Host)];
      var Found := TCommand.Create(Arguments[0])
          .Args(Arguments[1..])
          .Dir(Directory)
          .Stderr(TStdio.Inherit)
          .Output(False);
      if not Found.Status.Success then
        raise EPuyrig.Create(
          'the secret `' + Secret.Name + '`: `' + Secret.Arguments[0] + '` failed (' +
              Found.Status.ToString + ')'
        );
      Result := Found.StdoutText;
    end;
    TSecretSource.Prompt: Result := AskPassword(Secret.Place);
  end;
  // Editors and programs end their output with a new line that is no part of it
  Result := Result.TrimRight([#10, #13]);
end;

function TSecrets.KeyOf(const Name, Host: string): string;
begin
  Result := Name;
  for var Secret in FSecrets do
    if Secret.Name = Name then
      for var Argument in Secret.Arguments do
        if Argument.Contains(HostMark) then
          Result := Name + #10 + Host;
end;

procedure TSecrets.Give(const Name, Value: string);
begin
  FNames := FNames + [Name];
  FValues := FValues + [Value];
end;

function TSecrets.Value(const Name: string; const Host: string = ''): string;
begin
  // Several hosts may need the same one at the same time, but it is fetched, or asked for, only once
  FTurn.Acquire;
  try
    var Key := KeyOf(Name, Host);
    for var I := 0 to High(FNames) do
      if FNames[I] = Key then
        Exit(FValues[I]);
    for var Secret in FSecrets do
      if Secret.Name = Name then
      begin
        Result := Fetch(Secret, FDirectory, Host);
        if Result = '' then
          raise EPuyrig.Create(
            'the secret `' + Name + '` is empty' +
                IfThen(
                  Secret.Source = TSecretSource.Environment,
                  '; set the variable ' + Secret.Place +
                      ' (sudo passes it on only with --preserve-env=' + Secret.Place + ')'
                )
          );
        Give(Key, Result);
        Exit;
      end;
    raise EPuyrig.Create('there is no secret `' + Name + '`');
  finally
    FTurn.Release;
  end;
end;

function TSecrets.Hide(const Text: string): string;
begin
  Result := Text;
  for var Secret in FValues do
  begin
    Result := Result.Replace(Secret, '***');
    // One of several lines, such as a key, shows line by line
    if Secret.Contains(#10) then
      for var Line in Secret.Split([#10]) do
        if Length(Line.Trim) >= 8 then
          Result := Result.Replace(Line.Trim, '***');
  end;
end;

end.
