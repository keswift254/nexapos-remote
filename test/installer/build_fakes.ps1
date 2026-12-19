# Builds two stand-in NexaPOS runtimes for update_race_test.ps1:
# rt1 = a NexaPOS from before the fix, rt2 = one that checks the update signal.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$runner = (Resolve-Path (Join-Path $here '..\..\windows\runner')).Path
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual C++ build tools not found.' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
$out = Join-Path $env:RUNNER_TEMP 'fake-nexapos'
Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
function Write-Random([string] $path, [int] $length) {
  $bytes = New-Object byte[] $length
  $rng.GetBytes($bytes)
  [System.IO.File]::WriteAllBytes($path, $bytes)
}
foreach ($v in 1, 2) {
  $rt = Join-Path $out "rt$v"
  $obj = Join-Path $out "obj$v"
  New-Item -ItemType Directory -Force $rt, $obj, (Join-Path $rt 'data\flutter_assets\fonts') | Out-Null
  $guard = if ($v -eq 2) { '/DFAKE_CHECKS_UPDATE_GUARD' } else { '' }
  $script = Join-Path $obj 'build.cmd'
  @(
    '@echo off',
    "call `"$vcvars`" >nul || exit /b 1",
    "cl /nologo /O1 /LD /DFAKE_VERSION=$v `"$here\fake_plugin.cpp`" /Fo`"$obj\fake_plugin.obj`" /Fe`"$obj\fake_plugin.dll`" || exit /b 1",
    "cl /nologo /O1 /EHsc /DUNICODE /D_UNICODE /DFAKE_VERSION=$v $guard /I`"$runner`" `"$here\fake_nexapos.cpp`" /Fo`"$obj\fake_nexapos.obj`" /Fe`"$rt\nexapos_mobile.exe`" /link /SUBSYSTEM:WINDOWS `"$obj\fake_plugin.lib`" user32.lib || exit /b 1"
  ) | Set-Content $script -Encoding ascii
  cmd /c "`"$script`""
  if ($LASTEXITCODE -ne 0) { throw "Could not build stand-in NexaPOS v$v." }
  Copy-Item (Join-Path $obj 'fake_plugin.dll') (Join-Path $rt 'fake_plugin.dll')
  # Sizes like the real runtime, so copying takes a realistic time.
  Write-Random (Join-Path $rt 'data\app.so') 30MB
  Write-Random (Join-Path $rt 'zz_extra_plugin.dll') 2MB
  Write-Random (Join-Path $rt 'data\icudtl.dat') 1MB
  Write-Random (Join-Path $rt 'data\flutter_assets\AssetManifest.bin') 4KB
  Write-Random (Join-Path $rt 'data\flutter_assets\fonts\MaterialIcons-Regular.otf') 300KB
  Get-ChildItem $rt -Recurse -File | ForEach-Object { '{0,10} {1}' -f $_.Length, $_.FullName.Substring($rt.Length + 1) }
}
