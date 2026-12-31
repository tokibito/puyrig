// Asks the user for a password
unit Puyrig.Terminal;

interface

// Without showing it. Raises EPuyrig where there is nobody to ask, such as in CI
function AskPassword(const Prompt: string): string;

implementation

uses
  Puy.Console,
  Puyrig.Common,
  System.SysUtils;

function AskPassword(const Prompt: string): string;
begin
  if not TConsole.IsTerminal(TStandardStream.Input) then
    raise EPuyrig.Create(
      'cannot ask for "' + Prompt + '", as the standard input is not a terminal'
    );
  Write(ErrOutput, Prompt + ': ');
  var Typed: TBytes := nil;
  TConsole.WithRawMode(
    procedure
    begin
      var Buffer: TBytes;
      SetLength(Buffer, 1);
      while TConsole.Input.Read(Buffer, 1) = 1 do
        case Buffer[0] of
          10, 13: Break;
          8, 127:
            // The whole character, of which the bytes after the first are 128 to 191
            while Length(Typed) > 0 do
            begin
              var Last := Typed[High(Typed)];
              SetLength(Typed, Length(Typed) - 1);
              if (Last < 128) or (Last > 191) then
                Break;
            end;
        else
          Typed := Typed + Buffer;
        end;
    end
  );
  WriteLn(ErrOutput);
  Result := TEncoding.UTF8.GetString(Typed);
end;

end.
