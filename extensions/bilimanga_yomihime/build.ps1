$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$jdkBin = "C:\Program Files\Java\jdk-21.0.12.1\bin"
$javac = Join-Path $jdkBin "javac.exe"
$jarTool = Join-Path $jdkBin "jar.exe"
$suwayomiJar = "C:\Users\bainiao\Desktop\Suwayomi-Server\server\build\Suwayomi-Server-v2.4.1.jar"

if (-not (Test-Path $javac)) { throw "javac not found: $javac" }
if (-not (Test-Path $jarTool)) { throw "jar.exe not found: $jarTool" }
if (-not (Test-Path $suwayomiJar)) { throw "Suwayomi JAR not found: $suwayomiJar" }

$classesDir = Join-Path $scriptDir "build\classes"
$distDir = Join-Path $scriptDir "dist"
$outJar = Join-Path $distDir "bilimanga-yomihime-v1.0.0.jar"

if (Test-Path $classesDir) { Remove-Item $classesDir -Recurse -Force }
New-Item -ItemType Directory -Path $classesDir -Force | Out-Null
New-Item -ItemType Directory -Path $distDir -Force | Out-Null

$sources = Get-ChildItem (Join-Path $scriptDir "src") -Recurse -Filter "*.java" | ForEach-Object { $_.FullName }
if (-not $sources) { throw "No Java source files found" }

Write-Host "Compiling $($sources.Count) source file(s)..."
& $javac -encoding UTF-8 --release 17 -cp $suwayomiJar -d $classesDir $sources
if ($LASTEXITCODE -ne 0) { throw "javac failed with exit code $LASTEXITCODE" }

Copy-Item (Join-Path $scriptDir "AndroidManifest.xml") (Join-Path $classesDir "AndroidManifest.xml") -Force

if (Test-Path $outJar) { Remove-Item $outJar -Force }
& $jarTool cf $outJar -C $classesDir .
if ($LASTEXITCODE -ne 0) { throw "jar failed with exit code $LASTEXITCODE" }

Write-Host "Built: $outJar"
Get-Item $outJar | Select-Object FullName, Length, LastWriteTime
