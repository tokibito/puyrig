// Goes through the steps on the target
unit Puyrig.Runner;

interface

uses
  Puyrig.Steps,
  System.SysUtils;

type
  TMode = (Plan, Apply);

  // How a step went
  TReport = record
    // ok, to change, changed, unknown, running, FAILED or UNDONE
    State: string;
    Title: string;
    Place: string;
    Details: TArray<string>;
    // The lines to show
    function Text: string;
  end;

  TSummary = record
    Count: Integer;
    Unchanged: Integer;
    // For a plan: would change
    Changed: Integer;
    // For a plan: cannot be told before the steps in front have been applied
    Open: Integer;
    // Were all right, but are not at the end
    Undone: Integer;
    Failed: Boolean;
    function Text(Mode: TMode): string;
  end;

// Stops at the first step that fails. Print gets no secrets and nothing that controls a terminal
function RunSteps(
  const Steps: TArray<TStep>;
  const Target: TTarget;
  Mode: TMode;
  const Print: TProc<TReport>
): TSummary;

implementation

uses
  Puy.Tasks,
  Puyrig.Common;

function Indented(const Text: string): string;
begin
  Result := '    ' + Text.Replace(#10, #10'    ');
end;

function TSummary.Text(Mode: TMode): string;
begin
  var Parts: TArray<string> := [Unchanged.ToString + ' unchanged'];
  Parts := Parts + [Changed.ToString + IfThen(Mode = TMode.Plan, ' to change', ' changed')];
  if Open > 0 then
    Parts := Parts + [Open.ToString + ' not known yet'];
  if Undone > 0 then
    Parts := Parts + [Undone.ToString + ' undone by later steps']
  else if Failed then
    Parts := Parts + ['1 failed'];
  var Rest := Count - Unchanged - Changed - Open - Ord(Failed and (Undone = 0));
  if Rest > 0 then
    Parts := Parts + [Rest.ToString + ' not reached'];
  Result := Format(
    '%d %s: %s',
    [Count, IfThen(Count = 1, 'step', 'steps'), string.Join(', ', Parts)]
  );
end;

function TReport.Text: string;
begin
  Result := Format('%-9s %s  (%s)', [State, Title, Place]);
  for var Detail in Details do
    Result := Result + #10 + Indented(Detail);
end;

procedure PrintStep(
  const Print: TProc<TReport>;
  const State: string;
  const Step: TStep;
  const Details: TArray<string>
);
begin
  var Report := Default(TReport);
  Report.State := State;
  Report.Title := PlainText(Step.Title);
  Report.Place := Format('%s:%d', [Step.FileName, Step.Line]);
  for var Detail in Details do
    if Detail <> '' then
      Report.Details := Report.Details + [PlainText(Detail)];
  Print(Report);
end;

// Says so when a step takes long, such as a large package
procedure ApplyAloud(const Step: TStep; const Target: TTarget; const Print: TProc<TReport>);
begin
  TTask.Group(
    procedure(Group: TTaskGroup)
    begin
      var Watch := Group.Future(
        procedure
        begin
          var Seconds := 5;
          Sleep(5000);
          while True do
          begin
            PrintStep(Print, 'running', Step, [Format('for %d seconds', [Seconds])]);
            Sleep(60000);
            Inc(Seconds, 60);
          end;
        end
      );
      Step.Apply(Target);
      Watch.Cancel;
    end
  );
end;

// A step that a later one has undone would have changes again each time
procedure FindUndone(
  const Steps: TArray<TStep>;
  const Target: TTarget;
  const Print: TProc<TReport>;
  var Summary: TSummary
);
begin
  for var Step in Steps do
  begin
    if Step.Always then
      Continue;
    var Reason := '';
    try
      Reason := string.Join('; ', Step.Check(Target).Changes);
    except
      on E: EPuyrig do
        Reason := E.Message;
    end;
    if Reason = '' then
      Continue;
    Inc(Summary.Undone);
    PrintStep(Print, 'UNDONE', Step, ['a later step has undone this one: ' + Reason]);
  end;
  Summary.Failed := Summary.Undone > 0;
end;

function RunSteps(
  const Steps: TArray<TStep>;
  const Target: TTarget;
  Mode: TMode;
  const Print: TProc<TReport>
): TSummary;
begin
  var Show: TProc<TReport> := procedure(Report: TReport)
  begin
    if Target.Secrets <> nil then
    begin
      Report.Title := Target.Secrets.Hide(Report.Title);
      for var I := 0 to High(Report.Details) do
        Report.Details[I] := Target.Secrets.Hide(Report.Details[I]);
    end;
    Print(Report);
  end;
  Result := Default(TSummary);
  Result.Count := Length(Steps);
  for var Step in Steps do
  begin
    if Target.IsAlone then
    begin
      Result.Failed := True;
      Exit;
    end;
    var Difference := Default(TDifference);
    try
      Difference := Step.Check(Target);
      if Length(Difference.Changes) = 0 then
      begin
        Inc(Result.Unchanged);
        PrintStep(Show, 'ok', Step, nil);
        Continue;
      end;
      if Mode = TMode.Plan then
      begin
        Inc(Result.Changed);
        PrintStep(Show, 'to change', Step, Difference.Changes + [Difference.Diff]);
        Continue;
      end;
      ApplyAloud(Step, Target, Show);
      if not Step.Always then
      begin
        var Rest := Step.Check(Target);
        if Length(Rest.Changes) > 0 then
          raise EPuyrig.Create(
            'the step was applied, but is not as it should be: ' + string.Join('; ', Rest.Changes)
          );
      end;
      Inc(Result.Changed);
      PrintStep(Show, 'changed', Step, Difference.Changes + [Difference.Diff, Step.Output]);
    except
      // Of puyrig, of files and of programs that cannot start. Others are mistakes in puyrig, or
      // Ctrl+C
      on E: Exception do
      begin
        if not (E is EPuyrig) and not (E is EInOutError) then
          raise;
        if (Mode = TMode.Plan) and (Result.Changed + Result.Open > 0) then
        begin
          Inc(Result.Open);
          PrintStep(
            Show,
            'unknown',
            Step,
            ['it depends on the changes above; as it is now: ' + E.Message]
          );
          Continue;
        end;
        Result.Failed := True;
        PrintStep(Show, 'FAILED', Step, Difference.Changes + [E.Message]);
        Exit;
      end;
    end;
  end;
  if (Mode = TMode.Apply) and (Result.Changed > 0) then
    FindUndone(Steps, Target, Show, Result);
end;

end.
