# Installs Nabla the way a person does, starts it, looks whether it is well, closes it and removes it.
#   try-installer.ps1 -Version 0.7.5 [-Before 0.7.4] [-Folder 'C:\...'] -Pictures <folder>
# With -Before that release is installed and started first, and the new installer then runs as the app's updater runs it.
# With -Folder the app goes there instead of the usual place. Every line that starts with "BAD" fails the run.
param(
  [Parameter(Mandatory)] [string] $Version,
  [string] $Before = '',
  [string] $Folder = '',
  [Parameter(Mandatory)] [string] $Pictures
)
$ErrorActionPreference = 'Stop'
$script:bad = 0
$app = if ($Folder) { $Folder } else { Join-Path $env:LOCALAPPDATA 'Programs\nabla' }
$data = Join-Path $env:LOCALAPPDATA 'Nabla\data'
$origin = 'http://127.0.0.1:47217'
New-Item -ItemType Directory -Force $Pictures | Out-Null

function Say([bool] $ok, [string] $what) {
  if (-not $ok) { $script:bad++ }
  Write-Host ("{0} {1}" -f ($(if ($ok) { 'ok ' } else { 'BAD' })), $what)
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
  $file = Join-Path $env:RUNNER_TEMP "$of\nabla-windows-setup.exe"
  if ($Folder) { $words += "/D=$Folder" }          # NSIS takes the rest of the line as the folder, so it is last and has no quotes
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $done = Start-Process -FilePath $file -ArgumentList $words -Wait -PassThru
  Say ($done.ExitCode -eq 0) ("the installer of {0} ended with {1} after {2:n1} s" -f $of, $done.ExitCode, $clock.Elapsed.TotalSeconds)
}

function Look-Installed([string] $of) {
  $resources = Join-Path $app 'resources'
  Say (Test-Path (Join-Path $app 'Nabla.exe')) "Nabla.exe is in $app"
  Say (-not (Test-Path (Join-Path $resources 'finish.json'))) 'the installation is finished'
  foreach ($layer in 'python', 'app') { Say (Test-Path (Join-Path $resources "$layer\code.pack")) "$layer\code.pack is there" }
  Say (-not (Test-Path (Join-Path $app 'unpacking.tmp'))) 'nothing is left of the unpacking'
  $files = Get-ChildItem $app -Recurse -File
  Write-Host ("    {0} files, {1:n0} MB" -f $files.Count, (($files | Measure-Object Length -Sum).Sum / 1e6))
}

function Look-Running([string] $of, [Diagnostics.Stopwatch] $clock, [string] $picture) {
  $well = Wait-For 'the app to answer' 240 { Health }
  Say ($null -ne $well) ("the app answers after {0:n1} s" -f $clock.Elapsed.TotalSeconds)
  if (-not $well) { return $null }
  Say ($well.version -eq $of) "it says that it is $($well.version)"
  $engine = Wait-For 'the chat engine' 240 {
    try { $row = Get-Content (Join-Path $data 'engine.json') -Raw | ConvertFrom-Json; if ($row.pid -and $row.origin) { Invoke-RestMethod "$($row.origin)/api/nabla/health" -TimeoutSec 3 } } catch { $null }
  }
  Say ($null -ne $engine) ("the chat engine answers after {0:n1} s" -f $clock.Elapsed.TotalSeconds)
  Start-Sleep -Seconds 8
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $screen = [Windows.Forms.SystemInformation]::VirtualScreen
  $image = [Drawing.Bitmap]::new($screen.Width, $screen.Height)
  [Drawing.Graphics]::FromImage($image).CopyFromScreen($screen.Location, [Drawing.Point]::Empty, $screen.Size)
  $image.Save((Join-Path $Pictures "$picture.png"))
  return $well
}

function Close-App {
  & taskkill.exe /IM Nabla.exe | Out-Null          # asks the window to close, as a person does
  $closed = Wait-For 'the app to close' 90 { -not (Health) -and -not (Get-Process Nabla -ErrorAction SilentlyContinue) }
  Say ([bool] $closed) 'the app and its server closed'
}

try {
  if ($Before) {
    Write-Host "== $Before, as it was installed before"
    Install $Before @('/S')
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Process (Join-Path $app 'Nabla.exe')
    $old = Look-Running $Before $clock 'before'
    Close-App
    $kept = Get-ChildItem $data -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.FullName -notmatch '\\(logs|cache|runs)\\' } | ForEach-Object { $_.FullName }
    Write-Host "== $Version over it, as the app's updater runs it"
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Install $Version @('--updated', '/S', '--force-run')
    Look-Installed $Version
    $now = Look-Running $Version $clock 'updated'
    Say ($now -and $old -and $now.root -eq $old.root) 'it opened the same data folder'
    Say ($now -and $now.root_state -ne 'seeded') "the data folder was not made anew ($($now.root_state))"
    $gone = $kept | Where-Object { -not (Test-Path $_) }
    Write-Host "    $($kept.Count) files were in the data folder, $(@($gone).Count) of them are gone"
    @($gone) | Select-Object -First 10 | ForEach-Object { Write-Host "      gone: $_" }
  } else {
    Write-Host "== $Version on a computer that never had Nabla"
    Install $Version @('/S')
    Look-Installed $Version
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Start-Process (Join-Path $app 'Nabla.exe')
    $now = Look-Running $Version $clock 'new'
    Say ($now -and $now.root_state -eq 'seeded') "the first start filled the data folder ($($now.root_state))"
  }
  Close-App
  $clock = [Diagnostics.Stopwatch]::StartNew()
  Start-Process (Join-Path $app 'Nabla.exe')
  Look-Running $Version $clock 'second' | Out-Null
  Close-App

  Write-Host '== removing it'
  Start-Process (Join-Path $app 'Uninstall Nabla.exe') -ArgumentList '/S' -Wait
  Say ([bool] (Wait-For 'the uninstaller' 120 { -not (Test-Path (Join-Path $app 'Nabla.exe')) })) 'the app is gone'
  Say (Test-Path $data) "the person's data stayed"
} finally {
  if ($script:bad) {
    foreach ($log in 'desktop.log', 'backend.log') {
      $file = Join-Path $data "logs\$log"
      if (Test-Path $file) { Write-Host "--- the end of $log"; Get-Content $file -Tail 40 }
    }
  }
}
Write-Host "$script:bad things are not as they should be"
exit [int] ($script:bad -gt 0)
