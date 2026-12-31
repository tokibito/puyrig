// The way to a target. So far there is only the program `ssh`
unit Puyrig.Transport;

interface

uses
  System.SysUtils;

type
  // The input and the output of a command on the target
  IChannel = interface
    // 0 at the end
    function Read(var Buffer: TBytes): Integer;
    procedure Write(const Data: TBytes);
    procedure CloseInput;
    // Waits for the end. Diagnostics is what the way itself had to say, not the command
    function Finish(out Diagnostics: string): Integer;
    procedure Break_;
  end;

  ITransport = interface
    // Command goes to the shell of the user on the target. Returns before there is a connection
    function Open(const Address, Command: string): IChannel;
  end;

  TSshTransport = class(TRefObject, ITransport)
  public
    function Open(const Address, Command: string): IChannel;
  end;

implementation

uses
  Puy.Process,
  Puy.Tasks,
  Puyrig.Common;

type
  TSshChannel = class(TRefObject, IChannel)
  private
    FChild: TChildProcess;
    FListening: IFuture<string>;
  public
    constructor Create(const Child: TChildProcess);
    function Read(var Buffer: TBytes): Integer;
    procedure Write(const Data: TBytes);
    procedure CloseInput;
    function Finish(out Diagnostics: string): Integer;
    procedure Break_;
  end;

// The end of what comes, until there is no more
function Listen(const Child: TChildProcess): string;
const
  Longest = 4096;
begin
  var Kept: TBytes := nil;
  var Buffer: TBytes;
  SetLength(Buffer, 4096);
  while True do
  begin
    var Count := Child.Stderr.Read(Buffer, Length(Buffer));
    if Count = 0 then
      Break;
    Kept := Kept + Buffer[0..Count - 1];
    if Length(Kept) > Longest then
      Kept := Kept[Length(Kept) - Longest..];
  end;
  Result := PlainText(TEncoding.UTF8.GetString(Kept)).Trim;
end;

constructor TSshChannel.Create(const Child: TChildProcess);
begin
  FChild := Child;
  FListening := TTask.Detached<string>(
    function: string
    begin
      Result := Listen(Child);
    end
  );
end;

function TSshChannel.Read(var Buffer: TBytes): Integer;
begin
  Result := FChild.Stdout.Read(Buffer, Length(Buffer));
end;

procedure TSshChannel.Write(const Data: TBytes);
begin
  FChild.Stdin.WriteBuffer(Data, Length(Data));
end;

procedure TSshChannel.CloseInput;
begin
  FChild.Stdin.Close;
end;

procedure TSshChannel.Break_;
begin
  FChild.Kill;
end;

function TSshChannel.Finish(out Diagnostics: string): Integer;
begin
  var Status := FChild.Wait;
  Diagnostics := FListening.Value;
  Result := IfThen(Status.Kind = TExitKind.Exited, Integer(Status.Code), 255);
end;

function TSshTransport.Open(const Address, Command: string): IChannel;
begin
  // The configuration of the user has the say, but for what would get in the way of a program
  Result := TSshChannel.Create(
    TCommand.Create('ssh')
        .Args([
          '-T',
          '-o',
          'BatchMode=yes',
          '-o',
          'ConnectTimeout=15',
          '-o',
          'ServerAliveInterval=15',
          '-o',
          'ClearAllForwardings=yes',
          '-o',
          'RemoteCommand=none',
          '--',
          Address,
          Command
        ])
        .Stdin(TStdio.Pipe)
        .Stdout(TStdio.Pipe)
        .Stderr(TStdio.Pipe)
        .KillOnParentExit
        .Spawn
  );
end;

end.
