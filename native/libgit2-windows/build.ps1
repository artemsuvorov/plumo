# Builds Plumo's patched libgit2.dll for Windows x64 (M6, slice 2).
#
# What and why: libgit2 1.9.7, the version git2dart_binaries 1.14.1 ships,
# with one patch (winhttp-timeouts.patch) so that WinHTTP honors the
# connect and server timeouts set through git_libgit2_opts. Everything else
# matches git2dart_binaries' own Windows build (.github/actions/build-windows
# in DartGit-dev/git2dart_binaries): Ninja, MSVC x64, Release,
# -DUSE_SSH=libssh2, -DEXPERIMENTAL_SHA256=ON, upstream defaults otherwise
# (HTTPS through WinHTTP). The shipped libssh2.dll and OpenSSL DLLs are
# used unchanged; libgit2 links to libssh2.dll through an import library
# generated from that DLL's exports.
#
# Inputs are pinned by SHA-256; the output's SHA-256 is written beside it.
# Run from any folder:  powershell -File native\libgit2-windows\build.ps1
# Needs: Visual Studio 2022 or later with the C++ workload (it provides
# MSVC, CMake, and Ninja), tar.exe, and git (to apply the patch).

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$here = $PSScriptRoot
$repo = Resolve-Path (Join-Path $here '..\..')
$work = Join-Path $here '.build'

$sources = @(
  @{
    Name = 'libgit2-1.9.7.tar.gz'
    Url = 'https://github.com/libgit2/libgit2/archive/refs/tags/v1.9.7.tar.gz'
    Sha256 = '1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7'
    Folder = 'libgit2-1.9.7'
  },
  @{
    Name = 'libssh2-1.11.1.tar.gz'
    Url = 'https://github.com/libssh2/libssh2/archive/refs/tags/libssh2-1.11.1.tar.gz'
    Sha256 = '82b35c61c78b475647bdc981a183c5b5ab0d979e1caee94186e8f9150f2b0d0d'
    Folder = 'libssh2-libssh2-1.11.1'
  }
)

function Get-Sha256([string] $path) {
  (Get-FileHash -Algorithm SHA256 -LiteralPath $path).Hash.ToLowerInvariant()
}

New-Item -ItemType Directory -Force $work | Out-Null
$src = Join-Path $work 'src'
if (Test-Path $src) { Remove-Item -Recurse -Force $src }
New-Item -ItemType Directory -Force $src | Out-Null

foreach ($s in $sources) {
  $archive = Join-Path $work $s.Name
  if (-not (Test-Path $archive)) {
    Write-Host "Downloading $($s.Url)"
    Invoke-WebRequest -Uri $s.Url -OutFile $archive -UseBasicParsing
  }
  $actual = Get-Sha256 $archive
  if ($actual -ne $s.Sha256) {
    throw "$($s.Name): SHA-256 $actual, expected $($s.Sha256)"
  }
  # libgit2's test fixtures hold a symbolic link tar cannot create here;
  # the build does not use them.
  & tar.exe -xzf $archive -C $src --exclude '*/tests/resources/*'
  if ($LASTEXITCODE -ne 0) { throw "tar failed for $($s.Name)" }
}

$libgit2 = Join-Path $src 'libgit2-1.9.7'
$libssh2 = Join-Path $src 'libssh2-libssh2-1.11.1'

Write-Host 'Applying winhttp-timeouts.patch'
& git -C $libgit2 apply --verbose --whitespace=nowarn (Join-Path $here 'winhttp-timeouts.patch')
if ($LASTEXITCODE -ne 0) { throw 'the patch did not apply' }

# git2dart_binaries 1.14.1's Windows folder, from Plumo's package config.
$config = Get-Content (Join-Path $repo '.dart_tool\package_config.json') -Raw | ConvertFrom-Json
$pkg = $config.packages | Where-Object { $_.name -eq 'git2dart_binaries' }
$pkgRoot = [Uri]::new($pkg.rootUri).LocalPath
if ($pkgRoot -notmatch 'git2dart_binaries-1\.14\.1') {
  throw "git2dart_binaries is not 1.14.1: $pkgRoot"
}
$shipped = Join-Path $pkgRoot 'windows'

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual Studio with the C++ tools was not found' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'
# vcvars64.bat runs vswhere.exe by name.
$env:PATH = "$(Split-Path $vswhere);$env:PATH"

$build = Join-Path $work 'build'
if (Test-Path $build) { Remove-Item -Recurse -Force $build }
$lib = Join-Path $work 'lib'
New-Item -ItemType Directory -Force $lib | Out-Null

$ssh2Dll = Join-Path $shipped 'libssh2.dll'
$ssh2Def = Join-Path $lib 'libssh2.def'
$ssh2Lib = Join-Path $lib 'libssh2.lib'

# Runs [lines] in one cmd session with the MSVC environment, from a .cmd
# file (quoting survives that, unlike a command line passed to cmd /c).
function Invoke-Msvc([string] $name, [string[]] $lines) {
  $script = Join-Path $work "$name.cmd"
  $body = @('@echo off', "call `"$vcvars`" >nul || exit /b 1") +
    ($lines | ForEach-Object { "$_ || exit /b 1" })
  Set-Content -Encoding ascii -LiteralPath $script -Value $body
  & cmd.exe /c $script | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "$name failed" }
}

Invoke-Msvc 'exports' @("dumpbin /nologo /exports `"$ssh2Dll`" > `"$lib\exports.txt`"")

# The export table's names, in the module-definition format lib.exe reads.
$names = @(Get-Content (Join-Path $lib 'exports.txt') |
  Where-Object { $_ -match '^\s+\d+\s+[0-9A-F]+\s+[0-9A-F]{8}\s+(\S+)' } |
  ForEach-Object { $Matches[1] })
if ($names.Count -lt 100) { throw "libssh2.dll exports only $($names.Count) names" }
Set-Content -Encoding ascii -LiteralPath $ssh2Def -Value (@('LIBRARY libssh2.dll', 'EXPORTS') + $names)

Invoke-Msvc 'build' @(
  'set LINK=/Brepro',
  "lib /nologo /def:`"$ssh2Def`" /machine:x64 /out:`"$ssh2Lib`"",
  ("cmake -S `"$libgit2`" -B `"$build`" -G Ninja -DCMAKE_BUILD_TYPE=Release " +
    "-DUSE_SSH=libssh2 -DEXPERIMENTAL_SHA256=ON -DBUILD_TESTS=OFF -DBUILD_CLI=OFF " +
    "-DBUILD_EXAMPLES=OFF -DLIBSSH2_INCLUDE_DIR=`"$libssh2\include`" " +
    # /Brepro makes the output reproducible: here for the compiler, and in
    # the LINK variable above for the linker, because libgit2's CMake
    # replaces every linker flag it is given.
    "-DLIBSSH2_LIBRARY=`"$ssh2Lib`" -DCMAKE_C_FLAGS=/Brepro"),
  "cmake --build `"$build`" --parallel"
)

$dll = Get-ChildItem -Recurse -LiteralPath $build -Filter 'git2-experimental.dll' | Select-Object -First 1
if (-not $dll) { throw 'git2-experimental.dll was not built' }

$out = Join-Path $here 'libgit2.dll'
Copy-Item -LiteralPath $dll.FullName -Destination $out -Force
$hash = Get-Sha256 $out
Set-Content -Encoding ascii -LiteralPath (Join-Path $here 'libgit2.dll.sha256') -Value "$hash  libgit2.dll"

$msvc = (Get-ChildItem (Join-Path $vs 'VC\Tools\MSVC') | Sort-Object Name | Select-Object -Last 1).Name
Write-Host "Built $out"
Write-Host "SHA-256 $hash"
Write-Host "MSVC $msvc, Visual Studio at $vs"
