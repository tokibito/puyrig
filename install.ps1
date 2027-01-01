# Installs puyrig from the releases on GitHub, on Windows (x64 and arm64):
#
#     irm https://raw.githubusercontent.com/tokibito/puyrig/main/install.ps1 | iex
#
# Environment variables:
#   PUYRIG_VERSION       the version to install, such as `0.1.0`; the latest by default
#   PUYRIG_INSTALL_DIR   where to put the program; `%USERPROFILE%\.local\bin` by default
#   PUYRIG_ADD_TO_PATH   `1` adds that folder to the PATH of the user, `0` does not; asks by default
#   PUYRIG_SILENT        `1` asks nothing, shows only errors, and adds the folder to PATH unless
#                          PUYRIG_ADD_TO_PATH is `0`
#   PUYRIG_RELEASES_URL  where to download from instead of GitHub (a URL or a folder), for tests
#
# Run it again to update. It needs no administrator. Where it cannot ask, as in CI, it leaves PATH
# alone unless one of these variables says otherwise.
# Works in Windows PowerShell 5.1 and PowerShell 7.

# In a block, as `iex` would leave the variables and functions in the user's session
& {
    $ErrorActionPreference = 'Stop'
    # The progress bar makes downloads very slow in Windows PowerShell 5.1
    $ProgressPreference = 'SilentlyContinue'

    $silent = $env:PUYRIG_SILENT -eq '1'

    function Say([string] $Message) {
        if (-not $silent) { Write-Host "puyrig-install: $Message" }
    }

    # Not `exit`, which would close the user's terminal
    function Fail([string] $Message) {
        throw "puyrig-install: error: $Message"
    }

    function Get-File([string] $From, [string] $To) {
        try {
            if ($From -match '^https?://') {
                Invoke-WebRequest -UseBasicParsing -Uri $From -OutFile $To
            } else {
                Copy-Item -LiteralPath $From -Destination $To
            }
        } catch {
            Fail "cannot download ${From}: $($_.Exception.Message)"
        }
    }

    function Get-Sha256([string] $Path) {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
        } finally {
            $stream.Dispose()
            $sha.Dispose()
        }
    }

    function Test-Folder([string] $Folder, [string[]] $Paths) {
        $folders = ($Paths -join ';') -split ';' | ForEach-Object { $_.TrimEnd('\') }
        return $folders -contains $Folder.TrimEnd('\')
    }

    # `1` for yes, which Enter also means, and `0` for no or when nobody can answer
    function Read-Answer([string] $Question) {
        # At the end of a redirected input, Read-Host returns the same as for Enter
        if ($env:CI -or [Console]::IsInputRedirected -or -not [Environment]::UserInteractive) { return '0' }
        try {
            $answer = Read-Host $Question
        } catch {
            # PowerShell was started with -NonInteractive
            return '0'
        }
        if ($answer -match '^\s*(y|yes)?\s*$') { return '1' } else { return '0' }
    }

    function Add-UserPath([string] $Folder) {
        # Not with SetEnvironmentVariable, which would replace the likes of %USERPROFILE% in the other entries
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
        try {
            $old = $key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            $new = if ($old) { $old.TrimEnd(';') + ';' + $Folder } else { $Folder }
            $key.SetValue('Path', $new, [Microsoft.Win32.RegistryValueKind]::ExpandString)
        } finally {
            $key.Dispose()
        }
        # Removing a variable that does not exist still tells running programs, such as Explorer, to read them again
        [Environment]::SetEnvironmentVariable('PUYRIG_INSTALL_NOTIFY', $null, 'User')
    }

    # An emulated x64 process on Arm sees AMD64 in its environment, but not in the registry
    $arch = $env:PROCESSOR_ARCHITECTURE
    try {
        $key = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
        $arch = (Get-ItemProperty -LiteralPath $key -Name PROCESSOR_ARCHITECTURE).PROCESSOR_ARCHITECTURE
    } catch {
    }
    $target = switch ($arch) {
        'AMD64' { 'windows-x64' }
        'ARM64' { 'windows-arm64' }
        default { Fail "there is no release for Windows on '$arch'" }
    }

    # GitHub needs TLS 1.2, which Windows PowerShell 5.1 may not offer by default
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $url = if ($env:PUYRIG_RELEASES_URL) { $env:PUYRIG_RELEASES_URL } else { 'https://github.com/tokibito/puyrig/releases' }
    $url += if ($env:PUYRIG_VERSION) { '/download/v' + ($env:PUYRIG_VERSION -replace '^v', '') } else { '/latest/download' }
    $bin = if ($env:PUYRIG_INSTALL_DIR) { $env:PUYRIG_INSTALL_DIR } else { Join-Path $env:USERPROFILE '.local\bin' }
    $name = "puyrig-$target"
    $archive = "$name.zip"

    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) "puyrig-install-$([Guid]::NewGuid())"
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        Say "downloading $url/$archive"
        $sums = Join-Path $tmp 'SHA256SUMS'
        $zip = Join-Path $tmp $archive
        Get-File "$url/SHA256SUMS" $sums
        Get-File "$url/$archive" $zip
        $want = ''
        foreach ($line in [System.IO.File]::ReadAllLines($sums)) {
            $hash, $file = $line -split '\s+', 2
            if ($file -eq $archive) { $want = $hash }
        }
        if (-not $want) { Fail "SHA256SUMS of the release does not list $archive" }
        $got = Get-Sha256 $zip
        if ($got -ne $want) { Fail "the SHA-256 of $archive is '$got' instead of '$want'; nothing was installed, try again" }

        # Expand-Archive and Get-FileHash are scripts, which Windows does not run by default
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, (Join-Path $tmp 'unpacked'))

        $bin = (New-Item -ItemType Directory -Force -Path $bin).FullName
        $exe = Join-Path $bin 'puyrig.exe'
        Copy-Item -LiteralPath (Join-Path $tmp "unpacked/$name/puyrig.exe") -Destination "$exe.new" -Force
        if (Test-Path -LiteralPath $exe) {
            # A program that runs cannot be overwritten or deleted, but it can be renamed
            Move-Item -LiteralPath $exe -Destination "$exe.$([Guid]::NewGuid()).old"
        }
        Move-Item -LiteralPath "$exe.new" -Destination $exe
        # Those still in use stay until the next update
        Get-ChildItem -LiteralPath $bin -Filter 'puyrig.exe.*.old' | Remove-Item -Force -ErrorAction SilentlyContinue
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    $version = & $exe version
    if ($LASTEXITCODE -ne 0) { Fail "installed $exe, but it does not run on this computer" }
    Say "installed $version in $bin"

    $registered = @('User', 'Machine') | ForEach-Object { [Environment]::GetEnvironmentVariable('Path', $_) }
    if (Test-Folder $bin $registered) {
        # A terminal that was open before does not have it yet
        if (-not (Test-Folder $bin $env:Path)) { $env:Path += ";$bin" }
    } elseif (-not (Test-Folder $bin $env:Path)) {
        $add = $env:PUYRIG_ADD_TO_PATH
        if (-not $add) { $add = if ($silent) { '1' } else { Read-Answer "puyrig-install: add $bin to your PATH? [Y/n]" } }
        if ($add -eq '1') {
            Add-UserPath $bin
            $env:Path += ";$bin"
            # GitHub Actions starts each step with its own PATH, and takes additions from this file
            if ($env:GITHUB_PATH) { [System.IO.File]::AppendAllText($env:GITHUB_PATH, "$bin`n") }
            Say "added $bin to your PATH; programs that are already open see it after a restart"
        } else {
            Say "$bin is not in PATH; to add it, run this script again with `$env:PUYRIG_ADD_TO_PATH = '1'"
        }
    }
    # Where this script put it before, and where nothing updates it any more
    $before = if (-not $env:PUYRIG_INSTALL_DIR -and $env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'Programs\puyrig' }
    if ($before -and (Test-Path -LiteralPath (Join-Path $before 'puyrig.exe'))) {
        Say "an older puyrig is still in $before, and may run instead of this one; delete that folder"
    }
    Say 'next, see what to write: https://github.com/tokibito/puyrig#getting-started'
}
