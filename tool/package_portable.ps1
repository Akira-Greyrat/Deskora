#requires -Version 7.0
# Run after flutter build windows --release, from the repository root.
$ErrorActionPreference = 'Stop'
$version = (Select-String '^version:\s+(\d+\.\d+\.\d+)' pubspec.yaml).Matches[0].Groups[1].Value
$name = "Deskora-v$version-windows-x64-portable"
$release = (Resolve-Path 'build/windows/x64/runner/Release').Path
$vs = (Select-String '^CMAKE_GENERATOR_INSTANCE:INTERNAL=(.+)' 'build/windows/x64/CMakeCache.txt').Matches[0].Groups[1].Value
$crt = Get-ChildItem "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory |
    Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
if (!$crt) { throw 'Missing Visual C++ x64 redistributable directory.' }

$output = Join-Path $PWD 'build/portable'
$stage = Join-Path $output "$([guid]::NewGuid())/$name"
$zip = Join-Path $output "$name.zip"
if (Test-Path -LiteralPath $zip) { throw "Archive already exists at $zip" }
$null = New-Item -ItemType Directory -Path $stage
# Copy only runtime files. A previous launch may have created local user data.
foreach ($file in 'Deskora.exe','flutter_windows.dll','desktop_drop_plugin.dll',
                   'file_selector_windows_plugin.dll','dartjni.dll','sqlite3.dll','data') {
    Copy-Item -LiteralPath "$release/$file" -Destination $stage -Recurse
}
foreach ($dll in 'msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll') {
    Copy-Item -LiteralPath "$($crt.FullName)/$dll" -Destination $stage
}
Copy-Item -LiteralPath LICENSE,README.md -Destination $stage
Copy-Item -LiteralPath windows/runner/resources/app_icon.ico -Destination "$stage/Deskora.ico"
Copy-Item -LiteralPath windows/runner/resources/app_icon_graphite.ico -Destination "$stage/Deskora-Graphite.ico"
Copy-Item -LiteralPath windows/runner/resources/app_icon_cobalt.ico -Destination "$stage/Deskora-Cobalt.ico"
$null = New-Item -ItemType File -Path "$stage/portable.flag"
$stream = [IO.File]::OpenRead("$stage/data/flutter_assets/NOTICES.Z")
try {
    $gzip = [IO.Compression.GzipStream]::new($stream, [IO.Compression.CompressionMode]::Decompress)
    $reader = [IO.StreamReader]::new($gzip)
    try { [IO.File]::WriteAllText("$stage/ThirdPartyNotices.txt", $reader.ReadToEnd()) }
    finally { $reader.Dispose() }
} finally { $stream.Dispose() }
[IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)
Get-FileHash -LiteralPath $zip -Algorithm SHA256
