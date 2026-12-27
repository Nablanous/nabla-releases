# Installs Nabla the way a person does, starts it, looks whether it is well, closes it and removes it.
#   try-installer.ps1 -Version 0.7.5 [-Before 0.7.4] [-Folder 'C:\...'] [-Person <name>] [-TestBuild] -Pictures <folder>
# With -Before that release is installed and started first, and the new installer then runs as the app's updater runs it.
# With -Folder the app goes there instead of the usual place. With -Person all of it happens in a new account of that name without
# administrator rights, as on most computers. -TestBuild is for an installer of "Nabla Test", which has its own name, folders and
# port. The installers are in <Installers>\<version>. Every line that starts with "BAD" fails the run.
#
# GitHub's Windows has User Account Control off, so without -Person this runs with administrator rights, as on a computer of
# someone who turned it off. Nabla before 0.7.5 could not start there: that is said, but does not fail the run.
param(
  [Parameter(Mandatory)] [string] $Version,
  [string] $Before = '',
  [string] $Folder = '',
  [string] $Person = '',
  [switch] $TestBuild,
  [string] $Installers = $env:RUNNER_TEMP,
  [Parameter(Mandatory)] [string] $Pictures
)
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Pictures | Out-Null

if ($Person) {
  $word = 'Na1!' + [Guid]::NewGuid().ToString('N').Substring(0, 10)          # net.exe asks a question about more than 14 characters
  & net.exe user $Person $word /add | Out-Null
  if ($LASTEXITCODE) { throw "there is no account for $Person" }
  $shared = Join-Path $env:PUBLIC 'nabla-trial'
  New-Item -ItemType Directory -Force $shared | Out-Null
  foreach ($one in @($Version, $Before) | Where-Object { $_ }) { Copy-Item (Join-Path $Installers $one) $shared -Recurse }
  Copy-Item $PSCommandPath (Join-Path $shared 'try.ps1')
  & icacls.exe $Pictures /grant "${Person}:(OI)(CI)M" | Out-Null
  $words = @('-NoProfile', '-File', "`"$shared\try.ps1`"", '-Version', $Version, '-Installers', "`"$shared`"", '-Pictures', "`"$Pictures`"")
  if ($Before) { $words += '-Before', $Before }
  if ($TestBuild) { $words += '-TestBuild' }
  $said = Join-Path $shared 'said.txt'
  $who = [pscredential]::new($Person, (ConvertTo-SecureString $word -AsPlainText -Force))
  $run = Start-Process (Get-Process -Id $PID).Path -ArgumentList $words -Credential $who -LoadUserProfile -WorkingDirectory $shared `
    -RedirectStandardOutput $said -RedirectStandardError "$said.errors" -PassThru
  $null = $run.Handle          # without this the exit code is lost
  $ended = $run.WaitForExit(20 * 60 * 1000)          # earlier than the job's own limit, which would leave nothing to read
  Get-Content $said, "$said.errors" -Encoding utf8
  if (-not $ended) { Write-Host 'BAD it did not come to an end in 20 minutes'; exit 1 }
  exit $run.ExitCode
}

# A process that was started for another account carries the environment of the one that started it, and by it Windows finds the folders.
try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { }
$me = [Security.Principal.WindowsIdentity]::GetCurrent()
$mine = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\$($me.User.Value)").ProfileImagePath
if ($mine -and $env:USERPROFILE -ne $mine) {
  $env:USERPROFILE = $mine; $env:HOMEDRIVE = $mine.Substring(0, 2); $env:HOMEPATH = $mine.Substring(2); $env:USERNAME = $me.Name.Split('\')[-1]
  $env:LOCALAPPDATA = "$mine\AppData\Local"; $env:APPDATA = "$mine\AppData\Roaming"; $env:TEMP = $env:TMP = "$mine\AppData\Local\Temp"
}
$admin = ([Security.Principal.WindowsPrincipal] $me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$script:bad = 0
$script:judge = $true
$name, $product, $port = if ($TestBuild) { 'test-nabla', 'Nabla Test', 47218 } else { 'nabla', 'Nabla', 47217 }
$app = if ($Folder) { $Folder } else { Join-Path $env:LOCALAPPDATA "Programs\$name" }
$data = Join-Path $env:LOCALAPPDATA "$product\data"
$origin = "http://127.0.0.1:$port"
Write-Host "$($me.Name), administrator rights: $admin, $env:LOCALAPPDATA, $([Environment]::OSVersion.VersionString)"

function Say([bool] $ok, [string] $what) {
  if (-not $ok -and $script:judge) { $script:bad++ }
  Write-Host ("{0} {1}" -f ($(if ($ok) { 'ok ' } elseif ($script:judge) { 'BAD' } else { 'no, as known:' })), $what)
}

function Health { try { Invoke-RestMethod "$origin/health" -TimeoutSec 3 } catch { $null } }

function Wait-For([string] $what, [int] $seconds, [scriptblock] $test) {
  $clock = [Diagnostics.Stopwatch]::StartNew()
  while ($clock.Elapsed.TotalSeconds -lt $seconds) {
    $got = & $test
    if ($got) { return $got }
    Start-Sleep -Milliseconds 250
  }
  Write-Host "gave up waiting for $what after $seconds s"
  return $null
}

function Install([string] $of, [string[]] $words) {
  $file = Join-Path $Installers "$of\$name-windows-setup.exe"
  if ($Folder) { $words += "/D=$Folder" }          # NSIS takes the rest of the line as the folder, so it is last and has no quotes
  $clock = [Diagnostics.Stopwatch]::StartNew()
  # Not -Wait: that waits for everything the installer starts, and after an update that can be the app itself.
  $done = Start-Process -FilePath $file -ArgumentList $words -PassThru
  $null = $done.Handle
  $done.WaitForExit()
  Say ($done.ExitCode -eq 0) ("the installer of {0} ended with {1} after {2:n1} s" -f $of, $done.ExitCode, $clock.Elapsed.TotalSeconds)
}

function Look-Installed([string] $of) {
  $resources = Join-Path $app 'resources'
  Say (Test-Path (Join-Path $app "$product.exe")) "$product.exe is in $app"
  Say (-not (Test-Path (Join-Path $resources 'finish.json'))) 'the installation is finished'
  foreach ($layer in 'python', 'app') { Say (Test-Path (Join-Path $resources "$layer\code.pack")) "$layer\code.pack is there" }
  Say (-not (Test-Path (Join-Path $app 'unpacking.tmp'))) 'nothing is left of the unpacking'
  $files = Get-ChildItem $app -Recurse -File
  Write-Host ("    {0} files, {1:n0} MB" -f $files.Count, (($files | Measure-Object Length -Sum).Sum / 1e6))
}

function Save-Picture([string] $picture) {
  try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $screen = [Windows.Forms.SystemInformation]::VirtualScreen
    $image = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
    [Drawing.Graphics]::FromImage($image).CopyFromScreen($screen.Location, [Drawing.Point]::Empty, $screen.Size)
    $image.Save((Join-Path $Pictures "$picture.png"))
  } catch { Write-Host "    no picture '$picture': $($_.Exception.Message)" }
}

# Whose the files in the data folder are: the person's, also after a start with administrator rights, not those of "Administrators".
function Look-Owners {
  $others = Get-ChildItem $data -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\logs(\\|$)' } |
    Group-Object { (Get-Acl -LiteralPath $_.FullName -ErrorAction SilentlyContinue).Owner } | Sort-Object Count -Descending
  Write-Host "    owners in the data folder: $(($others | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ')"
}

function Look-Running([string] $of, [Diagnostics.Stopwatch] $clock, [string] $picture) {
  $well = Wait-For 'the app to answer' 120 { Health }
  Say ($null -ne $well) ("the app answers after {0:n1} s" -f $clock.Elapsed.TotalSeconds)
  if (-not $well) { Save-Picture $picture; return $null }
  Say ($well.version -eq $of) "it says that it is $($well.version)"
  $engine = Wait-For 'the chat engine' 120 {
    try { $row = Get-Content (Join-Path $data 'engine.json') -Raw | ConvertFrom-Json; if ($row.pid -and $row.origin) { Invoke-RestMethod "$($row.origin)/api/nabla/health" -TimeoutSec 3 } } catch { $null }
  }
  Say ($null -ne $engine) ("the chat engine answers after {0:n1} s" -f $clock.Elapsed.TotalSeconds)
  Start-Sleep -Seconds 8
  Save-Picture $picture
  return $well
}

function Close-App {
  & taskkill.exe /IM "$product.exe" 2>$null | Out-Null          # asks the window to close, as a person does; the processes without a window refuse
  $closed = Wait-For 'the app to close' 90 { -not (Health) -and -not (Get-Process $product -ErrorAction SilentlyContinue) }
  Say ([bool] $closed) 'the app and its server closed'
}

try {
  if ($Before) {
    Write-Host "== $Before, as it was installed before"
    Install $Before @('/S')
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Process (Join-Path $app "$product.exe")
    $script:judge = -not ($admin -and [version] $Before -lt [version] '0.7.5')
    $old = Look-Running $Before $clock 'before'
    Close-App
    $script:judge = $true
    $kept = Get-ChildItem $data -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\(logs|cache|runs)\\' } | ForEach-Object { $_.FullName }
    Write-Host "== $Version over it, as the app's updater runs it"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Install $Version @('--updated', '/S', '--force-run')
    Look-Installed $Version
    $now = Look-Running $Version $clock 'updated'
    Say ($now -and [IO.Path]::GetFullPath($now.root) -eq $data) "it opened the data folder $($now.root)"
    if ($old) { Say ($now -and $now.root_state -ne 'seeded') "the data folder was not made anew ($($now.root_state))" }
    else { Write-Host "    the data folder: $($now.root_state)" }
    $gone = $kept | Where-Object { -not (Test-Path $_) }
    Write-Host "    $($kept.Count) files were in the data folder, $(@($gone).Count) of them are gone"
    @($gone) | Select-Object -First 10 | ForEach-Object { Write-Host "      gone: $_" }
  } else {
    Write-Host "== $Version on a computer that never had Nabla"
    Install $Version @('/S')
    Look-Installed $Version
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Process (Join-Path $app "$product.exe")
    $now = Look-Running $Version $clock 'new'
    Say ($now -and $now.root_state -eq 'seeded') "the first start filled the data folder ($($now.root_state))"
  }
  Look-Owners
  Close-App
  $clock = [Diagnostics.Stopwatch]::StartNew()
  Start-Process (Join-Path $app "$product.exe")
  Look-Running $Version $clock 'second' | Out-Null
  Close-App

  Write-Host '== removing it'
  Start-Process (Join-Path $app "Uninstall $product.exe") -ArgumentList '/S' -Wait
  Say ([bool] (Wait-For 'the uninstaller' 120 { -not (Test-Path (Join-Path $app "$product.exe")) })) 'the app is gone'
  Say (Test-Path $data) "the person's data stayed"
} finally {
  if ($script:bad) {
    foreach ($log in 'desktop.log', 'backend.log', 'engine.log') {
      $file = Join-Path $data "logs\$log"
      if (Test-Path $file) { Write-Host "--- the end of $log"; Get-Content $file -Tail 40 }
    }
  }
}
Write-Host "$script:bad things are not as they should be"
exit [int] ($script:bad -gt 0)
