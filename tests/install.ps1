# Tests install.ps1 with a made-up release on disk. Needs neither the network nor a build.
# For Windows PowerShell 5.1; most of it also runs in PowerShell 7 on Linux
$ErrorActionPreference = 'Stop'
$windows = $env:OS -eq 'Windows_NT'
$shell = (Get-Process -Id $PID).Path
$script = Join-Path (Split-Path $PSScriptRoot) 'install.ps1'
$work = Join-Path ([System.IO.Path]::GetTempPath()) "puyrig-test-$([Guid]::NewGuid())"
$env:PUYRIG_RELEASES_URL = "$work/releases"
$env:PUYRIG_INSTALL_DIR = Join-Path $work "it's my bin"
$env:PUYRIG_VERSION = ''
$env:PUYRIG_SILENT = ''
$env:PUYRIG_ADD_TO_PATH = '0'
$env:GITHUB_PATH = "$work/github-path"
if (-not $windows) { $env:PROCESSOR_ARCHITECTURE = 'AMD64' }
$exe = Join-Path $env:PUYRIG_INSTALL_DIR 'puyrig.exe'
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Check([bool] $Condition, [string] $What) {
    if (-not $Condition) { throw "FAILED: $What`n$script:log" }
}

function New-Release([string] $Folder, [string] $Version) {
    $files = Join-Path $work "files-$Version"
    $program = Join-Path $files 'puyrig-windows-x64/puyrig.exe'
    New-Item -ItemType Directory -Force -Path (Split-Path $program), "$work/releases/$Folder" | Out-Null
    if ($windows) {
        # With an argument other than `version` it stays, like one that sets up servers
        Add-Type -OutputType ConsoleApplication -OutputAssembly $program -TypeDefinition @"
public class Program$($Version.Replace('.', '')) {
    public static void Main(string[] args) {
        if (args[0] == "version") System.Console.WriteLine("puyrig $Version");
        else System.Threading.Thread.Sleep(600000);
    }
}
"@
    } else {
        [System.IO.File]::WriteAllText($program, "#!/bin/sh`necho 'puyrig $Version'`n")
        chmod +x $program
    }
    $zip = "$work/releases/$Folder/puyrig-windows-x64.zip"
    Remove-Item $zip -ErrorAction SilentlyContinue
    [System.IO.Compression.ZipFile]::CreateFromDirectory($files, $zip)
    $hash = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLowerInvariant()
    [System.IO.File]::WriteAllText("$work/releases/$Folder/SHA256SUMS", "$hash  puyrig-windows-x64.zip`n")
}

# As users run it, with the policy that Windows has by default. True if it succeeds
function Install {
    $policy = if ($windows) { @('-ExecutionPolicy', 'Restricted') } else { @() }
    $command = "[System.IO.File]::ReadAllText('$script') | Invoke-Expression"
    # Windows PowerShell 5.1 makes an error of each line on the redirected standard error
    $ErrorActionPreference = 'Continue'
    $script:log = & $shell -NoProfile @policy -Command $command 2>&1 | Out-String -Width 1000
    return $LASTEXITCODE -eq 0
}

function Get-UserPath {
    return (Get-Item 'HKCU:\Environment').GetValue('Path', '', 'DoNotExpandEnvironmentNames')
}

function Set-UserPath([string] $Value) {
    Set-ItemProperty 'HKCU:\Environment' -Name Path -Value $Value -Type ExpandString
}

$running = $null
$userPath = if ($windows -and $env:CI) { Get-UserPath }
try {
    New-Release 'latest/download' '2.0.0'
    New-Release 'download/v1.0.0' '1.0.0'

    $env:PUYRIG_VERSION = '1.0.0'
    Check (Install) 'install a version'
    Check ((& $exe version) -eq 'puyrig 1.0.0') 'the version asked for is installed'
    Check ($log.Contains('is not in PATH')) 'say that the folder is not in PATH'
    $env:PUYRIG_ADD_TO_PATH = ''
    $ci = $env:CI
    $env:CI = 'true'
    Check (Install) 'do not wait for an answer in CI'
    Check ($log.Contains('is not in PATH')) 'leave PATH alone in CI'
    $env:CI = $ci
    $env:PUYRIG_ADD_TO_PATH = '0'
    $env:PUYRIG_SILENT = '1'
    Check (Install) 'install silently'
    Check (-not $log.Trim()) 'print nothing when silent'
    $env:PUYRIG_SILENT = ''

    if ($windows) { $running = Start-Process -FilePath $exe -ArgumentList run -PassThru -WindowStyle Hidden }
    $env:PUYRIG_VERSION = ''
    $path = $env:Path
    $env:Path = "$path;$env:PUYRIG_INSTALL_DIR"
    Check (Install) 'update to the latest, also while the old one runs'
    $env:Path = $path
    Check ((& $exe version) -eq 'puyrig 2.0.0') 'the latest version is installed'
    Check (-not $log.Contains('PATH')) 'say nothing of PATH when it is right'
    if ($windows) {
        Check (-not $running.HasExited) 'the old program still runs'
        $running.Kill()
        $running.WaitForExit()
    }
    Check (Install) 'install the same version again'
    Check (@(Get-ChildItem -LiteralPath $env:PUYRIG_INSTALL_DIR).Count -eq 1) 'the old programs are gone'

    New-Release 'latest/download' '3.0.0'
    [System.IO.File]::AppendAllText("$work/releases/latest/download/puyrig-windows-x64.zip", 'broken')
    Check (-not (Install)) 'refuse a wrong hash'
    Check ($log.Contains('nothing was installed')) 'say that the hash is wrong'
    $env:PUYRIG_VERSION = '9.9.9'
    Check (-not (Install)) 'refuse a version that does not exist'
    Check ((& $exe version) -eq 'puyrig 2.0.0') 'keep the old version after a failure'

    # The folder without any setting, and the one of earlier versions of the script
    $folder = $env:PUYRIG_INSTALL_DIR
    $env:PUYRIG_INSTALL_DIR = ''
    $env:PUYRIG_VERSION = '1.0.0'
    $real = $env:USERPROFILE, $env:LOCALAPPDATA
    $env:USERPROFILE = Join-Path $work 'home'
    $env:LOCALAPPDATA = Join-Path $work 'local'
    Check (Install) 'install without any setting'
    Check (Test-Path -LiteralPath (Join-Path $env:USERPROFILE '.local/bin/puyrig.exe')) 'it is in .local\bin'
    Check (-not $log.Contains('older')) 'say nothing of an older program when there is none'
    $before = Join-Path $env:LOCALAPPDATA 'Programs\puyrig'
    New-Item -ItemType Directory -Path $before | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $before 'puyrig.exe'), 'old')
    Check (Install) 'install beside an older one'
    Check ($log.Contains($before)) 'say where the older one is'
    $env:USERPROFILE, $env:LOCALAPPDATA = $real
    $env:PUYRIG_INSTALL_DIR = $folder

    # These change the PATH of the user for a moment, so only where nobody works
    if ($windows -and $env:CI) {
        $env:PUYRIG_VERSION = '1.0.0'
        $env:PUYRIG_ADD_TO_PATH = ''
        $folder = $env:PUYRIG_INSTALL_DIR
        Set-UserPath '%USERPROFILE%\made-up'

        $env:PUYRIG_SILENT = '1'
        Check (Install) 'install silently, with PATH'
        Check (-not $log.Trim()) 'print nothing when silent, with PATH'
        Check ((Get-UserPath) -eq "%USERPROFILE%\made-up;$folder") 'add the folder and keep the rest as it is'
        Check ([System.IO.File]::ReadAllText($env:GITHUB_PATH) -eq "$folder`n") 'add the folder for the next steps'
        Check (Install) 'install silently again'
        Check ((Get-UserPath) -eq "%USERPROFILE%\made-up;$folder") 'add the folder only once'
        $env:PUYRIG_SILENT = ''

        # In a window of its own, as nobody can be asked with a redirected input
        $env:CI = ''
        foreach ($answer in 'n', '') {
            Set-UserPath '%USERPROFILE%\made-up'
            $command = "function Read-Host { '$answer' }; [System.IO.File]::ReadAllText('$script') | Invoke-Expression; exit 0"
            $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
            $asked = Start-Process $shell "-NoProfile -EncodedCommand $encoded" -WindowStyle Hidden -Wait -PassThru
            Check ($asked.ExitCode -eq 0) "install with the answer '$answer'"
            Check ((Get-UserPath).EndsWith($folder) -eq ($answer -eq '')) "follow the answer '$answer'"
        }
        $env:CI = $ci
    }
} finally {
    if ($null -ne $userPath) { Set-UserPath $userPath }
    if ($running -and -not $running.HasExited) { $running.Kill() }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host 'install.ps1: all passed'
