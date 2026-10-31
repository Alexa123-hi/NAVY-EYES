# Pipeline del piloto en Windows. Desde cualquier carpeta:
#   powershell -ExecutionPolicy Bypass -File navi_eyes\tool\pilot_pipeline.ps1
# Los argumentos se pasan a tool/pilot_pipeline.py (por ejemplo, --labels weak).
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    & py -3.10 tool/pilot_pipeline.py @args
    exit $LASTEXITCODE
}
finally {
    Pop-Location
}
