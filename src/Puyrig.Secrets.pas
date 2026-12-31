// Passwords and the like: where they come from, and that they do not show
unit Puyrig.Secrets;

interface

type
  TSecretSource = (Environment, File_, Command);

  TSecret = record
    Name: string;
    Source: TSecretSource;
    // The name of a variable, or a path in the project
    Place: string;
    Arguments: TArray<string>;
  end;

  TSecrets = class(TRefObject)
  private
    FSecrets: TArray<TSecret>;
    FNames: TArray<string>;
    FValues: TArray<string>;
    FDirectory: string;
  public
    constructor Create(const ProjectDirectory: string);
    // Replaces one of the same name
    procedure Add(const Secret: TSecret);
    function Names: TArray<string>;
    // Fetches it the first time. Raises EPuyrig if that fails, or if it is empty
    function Value(const Name: string): string;
    // Text with `***` for all that has been fetched. Cannot find what a program has encoded
    function Hide(const Text: string): string;
  end;

implementation

uses
  Puy.Process,
  Puyrig.Common,
  System.IOUtils,
  System.SysUtils;

constructor TSecrets.Create(const ProjectDirectory: string);
begin
  FDirectory := ProjectDirectory;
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

function Fetch(const Secret: TSecret; const Directory: string): string;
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
      var Found := TCommand.Create(Secret.Arguments[0])
          .Args(Secret.Arguments[1..])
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
  end;
  // Editors and programs end their output with a new line that is no part of it
  Result := Result.TrimRight([#10, #13]);
end;

function TSecrets.Value(const Name: string): string;
begin
  for var I := 0 to High(FNames) do
    if FNames[I] = Name then
      Exit(FValues[I]);
  for var Secret in FSecrets do
    if Secret.Name = Name then
    begin
      Result := Fetch(Secret, FDirectory);
      if Result = '' then
        raise EPuyrig.Create(
          'the secret `' + Name + '` is empty' +
              IfThen(
                Secret.Source = TSecretSource.Environment,
                '; set the variable ' + Secret.Place +
                    ' (sudo passes it on only with --preserve-env=' +
                    Secret.Place + ')'
              )
        );
      FNames := FNames + [Name];
      FValues := FValues + [Result];
      Exit;
    end;
  raise EPuyrig.Create('there is no secret `' + Name + '`');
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
