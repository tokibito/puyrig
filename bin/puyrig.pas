program Main;

uses
  Puy.CommandLine,
  Puyrig.Cli;

begin
  ExitCode := RunCommandLine(TCommandLine.Arguments);
end.
