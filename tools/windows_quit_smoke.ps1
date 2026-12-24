# Opens and closes the built Rooster, for real, and fails unless it quits
# cleanly. A crash while quitting is easy to miss: the window is already off
# the screen, so all the user sees is Windows reporting a problem, or nothing.
# Every quit up to v1.51.3 ended in an access violation (flutter_window.cpp).
#
# Two ways out are checked, because they leave by different roads:
#   - a second launch, which hands over to the running Rooster and quits;
#   - the close button of the first.
#
#   pwsh tools/windows_quit_smoke.ps1 -Bundle rooster/build/windows/x64/runner/Release
param(
  [Parameter(Mandatory = $true)][string]$Bundle,
  [int]$StartupSeconds = 90,
  # Leaving the calls and closing the accounts may take 12 s and 5 s
  # (WindowManagement.close).
  [int]$QuitSeconds = 45
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class QuitNative {
  public delegate bool EnumProc(IntPtr hwnd, IntPtr lparam);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder s, int n);
  [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT r);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr w, IntPtr l);
  [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

  // The visible app window of a process at least this wide, or zero.
  public static IntPtr AppWindow(uint pid, int minWidth) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h, l) => {
      uint owner;
      GetWindowThreadProcessId(h, out owner);
      if (owner != pid || !IsWindowVisible(h)) return true;
      var name = new StringBuilder(256);
      GetClassName(h, name, 256);
      RECT r;
      GetWindowRect(h, out r);
      if (name.ToString() == "FLUTTER_RUNNER_WIN32_WINDOW" && r.Right - r.Left >= minWidth) {
        found = h;
        return false;
      }
      return true;
    }, IntPtr.Zero);
    return found;
  }
}
'@

$exe = Join-Path (Resolve-Path $Bundle) 'rooster.exe'
if (-not (Test-Path $exe)) { throw "no rooster.exe in $Bundle" }

$logs = @()
function Start-Rooster([string]$name) {
  $out = Join-Path $env:TEMP "rooster-quit-$name-stdout.log"
  $err = Join-Path $env:TEMP "rooster-quit-$name-stderr.log"
  $script:logs += $out, $err
  $process = Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) `
    -RedirectStandardOutput $out -RedirectStandardError $err -PassThru
  # Without a handle taken while it runs, .NET cannot tell the exit code later.
  $null = $process.Handle
  return $process
}

# True when the process left by itself, in time, with exit code 0.
function Test-CleanExit($process, [string]$what) {
  if (-not $process.WaitForExit($QuitSeconds * 1000)) {
    Write-Host "FAIL: $what did not quit in $QuitSeconds s"
    return $false
  }
  $exit = $process.ExitCode
  if ($exit -ne 0) {
    Write-Host ("FAIL: {0} crashed while quitting: exit code 0x{1:X8}" -f $what, $exit)
    return $false
  }
  Write-Host "OK: $what quit cleanly"
  return $true
}

$failed = $false
$first = Start-Rooster 'first'
$second = $null
try {
  # The app's own window, not the small loading one: only from there on does
  # closing go through Dart (WindowManagement.init).
  $window = [IntPtr]::Zero
  $deadline = (Get-Date).AddSeconds($StartupSeconds)
  while ((Get-Date) -lt $deadline -and $window -eq [IntPtr]::Zero) {
    if ($first.HasExited) { throw "Rooster exited with $($first.ExitCode) before showing its window" }
    $window = [QuitNative]::AppWindow([uint32]$first.Id, 600)
    Start-Sleep -Milliseconds 500
  }
  if ($window -eq [IntPtr]::Zero) { throw "Rooster did not open its window in $StartupSeconds s" }
  # Let the first screen settle.
  Start-Sleep -Seconds 5

  $second = Start-Rooster 'second'
  if (-not (Test-CleanExit $second 'the second launch')) { $failed = $true }
  if ($first.HasExited) { throw "the first Rooster went with the second: $($first.ExitCode)" }

  [void][QuitNative]::PostMessage($window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) # WM_CLOSE
  if (-not (Test-CleanExit $first 'Rooster')) { $failed = $true }
} catch {
  Write-Host "FAIL: $_"
  $failed = $true
} finally {
  foreach ($process in @($first, $second)) {
    if ($null -ne $process -and -not $process.HasExited) {
      Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
    }
  }
  if ($failed) {
    Start-Sleep -Seconds 1
    foreach ($log in $logs) {
      if ((Test-Path $log) -and (Get-Item $log).Length -gt 0) {
        Write-Host "---- $(Split-Path -Leaf $log) ----"
        Get-Content $log -Tail 40 | Write-Host
      }
    }
  }
}
if ($failed) { exit 1 }
