<#
.SYNOPSIS
  Builds a Windows x64 DirectML ONNX Runtime pack and manifest.json for Notation.

.DESCRIPTION
  Downloads Microsoft.ML.OnnxRuntime.DirectML and Microsoft.AI.DirectML from NuGet,
  extracts onnxruntime.dll and DirectML.dll into <OutDir>\directml-ort-<OrtVersion>,
  and generates a SHA-256 manifest.json compatible with downloadOnnxRuntimePack.

.EXAMPLE
  .\tool\gpu_runtime\make_pack_windows.ps1 -OutDir .\dist
#>
param(
  [Parameter(Mandatory = $true)]
  [string]$OutDir,
  [string]$OrtVersion = "1.28.0",
  [string]$DirectMlVersion = "1.15.4"
)

$ErrorActionPreference = "Stop"

$packName = "directml-ort-$OrtVersion"
$packDir = Join-Path $OutDir $packName
$workDir = Join-Path ([System.IO.Path]::GetTempPath()) ("notation-dml-pack-" + [System.Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Force -Path $workDir | Out-Null

try {
  $ortPkg = Join-Path $workDir "ort.nupkg"
  $dmlPkg = Join-Path $workDir "dml.nupkg"
  $ortDir = Join-Path $workDir "ort"
  $dmlDir = Join-Path $workDir "dml"

  Write-Host "Downloading Microsoft.ML.OnnxRuntime.DirectML $OrtVersion..."
  Invoke-WebRequest -Uri "https://www.nuget.org/api/v2/package/Microsoft.ML.OnnxRuntime.DirectML/$OrtVersion" -OutFile $ortPkg
  Write-Host "Downloading Microsoft.AI.DirectML $DirectMlVersion..."
  Invoke-WebRequest -Uri "https://www.nuget.org/api/v2/package/Microsoft.AI.DirectML/$DirectMlVersion" -OutFile $dmlPkg

  Expand-Archive -Path $ortPkg -DestinationPath $ortDir -Force
  Expand-Archive -Path $dmlPkg -DestinationPath $dmlDir -Force

  if (Test-Path $packDir) {
    Remove-Item -Recurse -Force $packDir
  }
  New-Item -ItemType Directory -Force -Path $packDir | Out-Null

  Copy-Item (Join-Path $ortDir "runtimes\win-x64\native\onnxruntime.dll") (Join-Path $packDir "onnxruntime.dll") -Force
  Copy-Item (Join-Path $dmlDir "bin\x64-win\DirectML.dll") (Join-Path $packDir "DirectML.dll") -Force

  $ortLicense = Join-Path $ortDir "LICENSE"
  if (Test-Path $ortLicense) {
    Copy-Item $ortLicense (Join-Path $packDir "LICENSE-ONNXRUNTIME.txt") -Force
  }
  $dmlLicense = Join-Path $dmlDir "LICENSE.txt"
  if (Test-Path $dmlLicense) {
    Copy-Item $dmlLicense (Join-Path $packDir "LICENSE-DIRECTML.txt") -Force
  }

  $files = @()
  Get-ChildItem -Path $packDir -File | Sort-Object Name | ForEach-Object {
    $hash = (Get-FileHash -Path $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
    $files += @{
      path = $_.Name
      bytes = $_.Length
      sha256 = $hash
    }
  }

  $manifest = @{
    name = $packName
    files = $files
  }
  $manifestJson = $manifest | ConvertTo-Json -Depth 5
  Set-Content -Path (Join-Path $packDir "manifest.json") -Value $manifestJson -Encoding UTF8
  Write-Host "pack written: $packDir"
} finally {
  if (Test-Path $workDir) {
    Remove-Item -Recurse -Force $workDir
  }
}
