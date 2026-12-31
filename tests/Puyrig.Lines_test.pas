unit Puyrig.Lines_test;

interface

implementation

uses
  Puy.Testing,
  Puy.Toml,
  Puyrig.Lines,
  System.SysUtils;

[Test]
procedure FindsTheLines;
begin
  var Text := '''
    # a comment with = and [x]
    top = 1

    [vars]
    a = "x # not a comment"
    "b c" = 'y'
    d.e = 2

    [[step]]
    apt = [ # [
      "one",
      "]two", # ]
      'three',
    ]

    [[step]]
    shell = """
    [vars]
    a = "quoted" \""" \
    ""\""""
    env = { A = "1", B = { C = "}" } }
    creates = ~~~
    x = 1
    ~~~ # z
    dir = ""

    [step.deep]
    z = 1979-05-27T07:32:00Z
    '''.Replace('~', '''');
  // Only for texts that are right
  TToml.Parse(Text);
  var Lines := TTomlLines.Create(Text);
  Assert(Lines.Find(['top']) = 2);
  Assert(Lines.Find(['vars']) = 4);
  Assert(Lines.Find(['vars', 'a']) = 5);
  Assert(Lines.Find(['vars', 'b c']) = 6);
  Assert(Lines.Find(['vars', 'd', 'e']) = 7);
  Assert(Lines.Find(['step', '0']) = 9);
  Assert(Lines.Find(['step', '0', 'apt']) = 10);
  Assert(Lines.Find(['step', '0', 'apt', '1']) = 12);
  Assert(Lines.Find(['step', '0', 'apt', '2']) = 13);
  Assert(Lines.Find(['step', '1']) = 16);
  Assert(Lines.Find(['step', '1', 'shell']) = 17);
  Assert(Lines.Find(['step', '1', 'env', 'B', 'C']) = 21);
  Assert(Lines.Find(['step', '1', 'creates']) = 22);
  Assert(Lines.Find(['step', '1', 'dir']) = 25);
  Assert(Lines.Find(['step', '1', 'deep', 'z']) = 28);
  // What is not there: the line of what is around it
  Assert(Lines.Find(['step', '1', 'nothing']) = 16);
  Assert(Lines.Find(['nothing']) = 1);
end;

end.
