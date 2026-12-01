param(
    [ValidateSet('debug', 'release')]
    [string]$BuildType = 'release'
)
$ErrorActionPreference = 'Stop'
$vineRoot = Split-Path -Parent $PSScriptRoot
$previousJavaOptions = $env:JAVA_TOOL_OPTIONS
$previousLocation = Get-Location
try {
    Set-Location -LiteralPath (Join-Path $vineRoot 'App-mobile')
    if ($env:OS -eq 'Windows_NT') {
        # Some JDK/Windows combinations cannot connect their AF_UNIX pipes.
        # A missing directory forces the supported TCP fallback for this build.
        $vineSocketDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ('vine-no-unix-' + [guid]::NewGuid().ToString('N'))
        $env:JAVA_TOOL_OPTIONS = ($previousJavaOptions + ' "-Djdk.net.unixdomain.tmpdir=' + $vineSocketDirectory + '"').Trim()
    }
    & flutter build apk "--$BuildType"
    if ($LASTEXITCODE -ne 0) { throw "Compilation Android interrompue (code $LASTEXITCODE)." }
} finally {
    $env:JAVA_TOOL_OPTIONS = $previousJavaOptions
    Set-Location -LiteralPath $previousLocation.Path
}
