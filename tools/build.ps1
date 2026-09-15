# Builds the CurseForge upload zip.
#
#   .\tools\build.ps1
#
# Produces dist\Texturizer-<version>.zip with a single top-level Texturizer\
# folder holding Texturizer.toc. WoW loads a folder only when it contains a .toc
# named after it, so those two names are locked together and to the addon's name
# -- that is what made the 2026 rename a directory move rather than a text change.
#
# Ships only what the addon loads, plus the readme and licence. tests\ and tools\
# are development-only: the suite is 32K and the generator pulls files off the
# internet, neither of which belongs in a player's AddOns folder.
#
# Runs the test suite first and refuses to build if it fails.
#
# Ported from a sibling addon's build script. Note that PowerShell is
# case-insensitive -- $h and $H are the same variable, which silently broke a
# render script once -- so names here differ by more than case.

param([switch] $SkipTests)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $root 'dist'

# --- version comes from the TOC, so there's one source of truth ---
$toc = Get-Content (Join-Path $root 'Texturizer.toc') -Encoding UTF8
$version = ($toc | Select-String '^## Version:\s*(.+)$').Matches[0].Groups[1].Value.Trim()
$interface = ($toc | Select-String '^## Interface:\s*(.+)$').Matches[0].Groups[1].Value.Trim()
"Texturizer $version  (Interface $interface)"

# --- does that interface number match the client actually installed? ---
#
# The rule in this project is that the number comes from .build.info and is never
# copied from another addon. Checking it here makes that mechanical. It's a
# warning rather than an error on purpose: building an addon for the previous
# patch is a legitimate thing to do, and the client updates on Blizzard's
# schedule rather than yours.
#
# The TOC may declare SEVERAL versions -- one build covering the live client and
# a PTR -- so the test is that the installed client is somewhere in the list,
# not that it equals it. Setting a single future number here once made the live
# client refuse to load a sibling addon outright.
$declared = @($interface -split ',' | ForEach-Object { $_.Trim() })
$clientRoot = $root
1..4 | ForEach-Object { $clientRoot = Split-Path -Parent $clientRoot }
$buildInfo = Join-Path $clientRoot '.build.info'
if (Test-Path $buildInfo) {
	$rows = Get-Content $buildInfo
	$headers = $rows[0] -split '\|'
	$verColumn = -1
	for ($i = 0; $i -lt $headers.Count; $i++) {
		if ($headers[$i] -like 'Version!*') { $verColumn = $i }
	}
	if ($verColumn -ge 0 -and $rows.Count -gt 1) {
		$build = ($rows[1] -split '\|')[$verColumn]
		if ($build -match '^(\d+)\.(\d+)\.(\d+)') {
			# 12.0.7.68453 -> 120007. Minor and patch get two digits each.
			$expected = [int]$Matches[1] * 10000 + [int]$Matches[2] * 100 + [int]$Matches[3]
			if ($declared -notcontains "$expected") {
				Write-Warning "TOC declares $interface but the installed client is $build (= $expected)."
			} else {
				"client: $build is covered ($expected in $interface)"
			}
		}
	}
}

# --- tests ---
$shippedLua = @('Sheets.lua', 'Atlases.lua', 'Texturizer.lua')
if (-not $SkipTests) {
	$luajit = Get-Command luajit -ErrorAction SilentlyContinue
	if (-not $luajit) {
		Write-Warning "luajit not found - skipping tests. Install it or pass -SkipTests to silence this."
	} else {
		foreach ($f in $shippedLua) {
			& luajit -bl (Join-Path $root $f) > $null 2>$null
			if ($LASTEXITCODE -ne 0) { throw "$f does not compile" }
		}
		# Calling a file-scope local above its declaration compiles fine and fails
		# only when it runs -- which took out a whole options panel once.
		& luajit (Join-Path $root 'tools\check_order.lua')
		if ($LASTEXITCODE -ne 0) { throw "forward reference to a file-scope local" }
		$testOutput = & luajit (Join-Path $root 'tests\test_texturizer.lua')
		if ($LASTEXITCODE -ne 0) { $testOutput | Select-Object -Last 20; throw "test suite failed" }
		"tests: $($testOutput | Select-Object -Last 1)"
	}
}

# --- guard: no byte-order mark on the .toc ---
#
# WoW reads the .toc line by line looking for "## Directive:" at the start of a
# line. A UTF-8 BOM sits in front of the very first one, so "## Interface" is not
# seen and the addon reports as out of date -- silently. Windows PowerShell's
# Set-Content -Encoding utf8 writes a BOM, which is how it got into this addon's
# dev loader and hid there for two releases. Checked here because the .toc is
# copied byte for byte into the zip.
$tocBytes = [System.IO.File]::ReadAllBytes((Join-Path $root 'Texturizer.toc'))
if ($tocBytes.Length -ge 3 -and $tocBytes[0] -eq 0xEF -and $tocBytes[1] -eq 0xBB -and $tocBytes[2] -eq 0xBF) {
	throw "Texturizer.toc starts with a UTF-8 BOM - WoW will not read '## Interface'. Rewrite it with UTF8Encoding(`$false)."
}
"toc:   no BOM"

# --- guard: the licence that ships must be the one the TOC claims ---
#
# 1.0.0 and 1.0.1 shipped LICENSE.txt, which is the MIT text, while the TOC said
# All Rights Reserved -- so the published builds gave away rights the TOC
# reserved. The relicense added LICENSE beside it and never removed the old file,
# and this list still named the old one. A licence grant cannot be withdrawn from
# anyone who already has it, so the only fix is never shipping the wrong one
# again. Hence a guard rather than a comment.
$licenseTag = ($toc | Select-String '^## X-License:\s*(.+)$')
if ($licenseTag) {
	$claimed = $licenseTag.Matches[0].Groups[1].Value.Trim()
	$licenseText = Get-Content (Join-Path $root 'LICENSE') -Encoding UTF8 -Raw
	if ($claimed -match 'All Rights Reserved' -and $licenseText -match 'MIT License') {
		throw "LICENSE is the MIT text but the TOC claims '$claimed'."
	}
	"lic:   LICENSE agrees with '$claimed'"
}
if (Test-Path (Join-Path $root 'LICENSE.txt')) {
	throw "LICENSE.txt is still present - it is the stale MIT text. Delete it; LICENSE is the one that ships."
}

# --- what ships ---
#
# USAGE.md (not README.md) is the user-facing guide -- README.md is the technical
# landing page for the GitHub repo and DESIGN.md the design rationale, both
# development docs that don't belong in a player's AddOns folder. BACKLOG.md is
# dev-only too. CHANGELOG.md is optional. Everything else is required, and a
# missing file is a build failure rather than a quiet omission.
$files = @('Texturizer.toc', 'Sheets.lua', 'Atlases.lua', 'Texturizer.lua', 'USAGE.md', 'LICENSE')
$optional = @('CHANGELOG.md')
foreach ($f in $optional) {
	if (Test-Path (Join-Path $root $f)) { $files += $f }
}

# --- guard: the TOC's file list and the shipped file list must agree ---
#
# The TOC is what WoW actually loads, so it is the authority. Two ways to get
# this wrong, both silent: add a Lua file to the TOC and forget to ship it (the
# addon errors on load for everyone but you, because your working copy has it),
# or add one to the repo and forget to list it (it ships as dead weight and never
# loads). Comparing the two lists catches both.
$tocLua = @($toc | Where-Object { $_ -match '^\s*[^#\s].*\.lua\s*$' } | ForEach-Object { $_.Trim() })
$notShipped = @($tocLua | Where-Object { $files -notcontains $_ })
if ($notShipped.Count) {
	throw "the TOC loads files that aren't being shipped: $($notShipped -join ', ')"
}
$notLoaded = @($files | Where-Object { $_ -like '*.lua' -and $tocLua -notcontains $_ })
if ($notLoaded.Count) {
	throw "shipping Lua the TOC never loads: $($notLoaded -join ', ')"
}
"toc:   $($tocLua.Count) Lua file(s) loaded, all shipped"

# --- guard: the generated sheet list is really the generated sheet list ---
#
# Sheets.lua is 193K of generated data and the one file nobody reads before
# shipping. An interrupted or half-written generator run still parses, so the
# suite passing isn't proof on its own -- it would happily test four sheets. Hold
# the shipped copy to the count in its own header.
$sheetsPath = Join-Path $root 'Sheets.lua'
$sheetsHead = (Get-Content $sheetsPath -TotalCount 20) -join "`n"
if ($sheetsHead -notmatch '(\d+)\s+sheets,\s+(\d+)\s+pieces of art') {
	throw "Sheets.lua has no generator header - was it produced by tools\gen_sheets.lua?"
}
$claimed = [int]$Matches[1]
# A row is a line of the data string: path, four numbers, maybe a label, tabs
# between. An unnamed sheet's line starts with the tab its empty path leaves.
$actual = @(Select-String -Path $sheetsPath -CaseSensitive -Pattern '^[^\t]*\t\d+\t\d+\t\d+\t\d+(\t[^\t]+)?$').Count
if ($actual -ne $claimed) {
	throw "Sheets.lua claims $claimed sheets but holds $actual - regenerate it."
}
if ($claimed -lt 2000) {
	throw "Sheets.lua only holds $claimed sheets, which is far short of a full run."
}
"data:  $claimed sheets, $($Matches[2]) pieces of art"

# --- guard: and so is the generated atlas list ---
#
# Same argument as above, and a worse failure: Atlases.lua is half a megabyte
# nobody reads, and a short one doesn't look broken -- the browse list just
# quietly holds less art than the client has. Its header counts the sheets it
# has entries for, which is fewer than the total, because a sheet whose art
# carries no committed name gets no entry at all.
$atlasPath = Join-Path $root 'Atlases.lua'
$atlasHead = (Get-Content $atlasPath -TotalCount 20) -join "`n"
if ($atlasHead -notmatch '(\d+)\s+names across\s+(\d+)\s+of the') {
	throw "Atlases.lua has no generator header - was it produced by tools\gen_sheets.lua?"
}
$claimedNames, $claimedSheets = [int]$Matches[1], [int]$Matches[2]
$atlasRows = @(Select-String -Path $atlasPath -Pattern '^\s*\[\d+\]\s*=').Count
if ($atlasRows -ne $claimedSheets) {
	throw "Atlases.lua claims art for $claimedSheets sheets but holds $atlasRows - regenerate it."
}
if ($claimedNames -lt 10000) {
	throw "Atlases.lua only holds $claimedNames names, which is far short of a full run."
}
"data:  $claimedNames atlas names across $atlasRows sheets"

# The two files come out of one generator run and are useless apart: a stale
# Atlases.lua means art attributed to a sheet it isn't on. Both builds are read
# here rather than reusing the one the staleness check below finds, because that
# check runs after this and reuse would silently compare a variable that is
# still empty.
$sheetsBuild = if ($sheetsHead -match 'client build (\d+\.\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
$atlasBuild = if ($atlasHead -match 'client build (\d+\.\d+\.\d+\.\d+)') { $Matches[1] } else { $null }
if ($sheetsBuild -ne $atlasBuild) {
	throw "Sheets.lua is built for $sheetsBuild but Atlases.lua for $atlasBuild - regenerate both."
}

# --- is the catalogue built for the client that's installed? ---
#
# Sheets.lua is a snapshot of one patch's art. Nothing about a stale one looks
# wrong -- it loads, it browses, it just quietly lacks everything added since,
# which for a tool whose whole job is "show me what art exists" is the failure
# that matters most. The header records which build it came from, so compare it.
#
# A warning, not an error: the catalogue can only be regenerated once wago.tools
# and the community listfile have caught up with a new build, which is days
# behind a patch going live. Shipping a compatibility bump against last patch's
# catalogue is legitimate; shipping it without knowing is not.
if ($sheetsHead -match 'client build (\d+\.\d+\.\d+\.\d+)') {
	$dataBuild = $Matches[1]
	if ($build -and $dataBuild -ne $build) {
		Write-Warning "Sheets.lua was built for $dataBuild but the installed client is $build - regenerate with tools\gen_sheets.lua to pick up new art."
	} else {
		"data:  catalogue matches the installed client ($dataBuild)"
	}
}

$staging = Join-Path $dist 'Texturizer'
if (Test-Path $dist) { Remove-Item $dist -Recurse -Force }
New-Item -ItemType Directory -Path $staging -Force | Out-Null

# Lua files get their debug blocks stripped on the way into the package; anything
# else is copied as-is. The markers stay in the working tree so the diagnostics
# are always available locally -- only the shipped copy loses them.
function Remove-DebugBlocks {
	param([string] $Source, [string] $Destination)

	$kept = New-Object System.Collections.Generic.List[string]
	$depth = 0
	$stripped = 0
	$lineNo = 0

	foreach ($line in [System.IO.File]::ReadAllLines($Source)) {
		$lineNo++
		if ($line -match '^\s*--@debug@\s*$') { $depth++; continue }
		if ($line -match '^\s*--@end-debug@\s*$') {
			$depth--
			if ($depth -lt 0) { throw "${Source}:${lineNo}: --@end-debug@ with no matching --@debug@" }
			continue
		}
		if ($depth -gt 0) { $stripped++; continue }
		$kept.Add($line)
	}

	if ($depth -ne 0) { throw "${Source}: $depth unclosed --@debug@ block(s)" }

	[System.IO.File]::WriteAllLines($Destination, $kept)
	return $stripped
}

$strippedTotal = 0
foreach ($f in $files) {
	$sourcePath = Join-Path $root $f
	if (-not (Test-Path $sourcePath)) { throw "missing required file: $f" }
	$destPath = Join-Path $staging $f
	if ($f -like '*.lua') {
		$strippedTotal += Remove-DebugBlocks -Source $sourcePath -Destination $destPath
	} else {
		Copy-Item $sourcePath $destPath
	}
}
"debug: stripped $strippedTotal line(s) from the shipped Lua"

# The stripped copies must still compile and must not mention a debug marker, or
# a shipped file would call something that no longer exists.
if (Get-Command luajit -ErrorAction SilentlyContinue) {
	foreach ($f in $shippedLua) {
		& luajit -bl (Join-Path $staging $f) > $null 2>$null
		if ($LASTEXITCODE -ne 0) { throw "$f does not compile after stripping debug blocks" }
	}
}
$leftovers = Select-String -Path (Join-Path $staging '*.lua') -Pattern '@debug@'
if ($leftovers) {
	$leftovers | ForEach-Object { "  $($_.Filename):$($_.LineNumber) $($_.Line.Trim())" }
	throw "debug code survived stripping"
}
"debug: shipped copies compile and carry no markers"

# --- zip ---
# Entries are written by hand rather than with Compress-Archive or
# ZipFile::CreateFromDirectory. Both of those name entries using the platform
# separator, so on Windows PowerShell (.NET Framework) they emit
# "Texturizer\Sheets.lua". The zip spec mandates '/'. WoW and most unzippers
# tolerate backslashes, but it is not worth betting an upload on, and the fix is
# only a few lines.
# ZipArchive/ZipArchiveMode live in System.IO.Compression; ZipFile (used by the
# verify pass below) lives in System.IO.Compression.FileSystem. Both are needed.
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = Join-Path $dist "Texturizer-$version.zip"

$stream = [System.IO.File]::Open($zip, [System.IO.FileMode]::Create)
try {
	$archive = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create)
	try {
		foreach ($file in Get-ChildItem $staging -Recurse -File | Sort-Object FullName) {
			$rel = $file.FullName.Substring($staging.Length + 1).Replace('\', '/')
			$entry = $archive.CreateEntry("Texturizer/$rel", [System.IO.Compression.CompressionLevel]::Optimal)
			$entryStream = $entry.Open()
			try {
				$bytes = [System.IO.File]::ReadAllBytes($file.FullName)
				$entryStream.Write($bytes, 0, $bytes.Length)
			} finally { $entryStream.Dispose() }
		}
	} finally { $archive.Dispose() }
} finally { $stream.Dispose() }

Remove-Item $staging -Recurse -Force

# --- verify what we just wrote, rather than assume ---
$check = [System.IO.Compression.ZipFile]::OpenRead($zip)
try {
	$names = $check.Entries | ForEach-Object { $_.FullName }
	$backslashes = @($names | Where-Object { $_ -like '*\*' })
	if ($backslashes.Count) { throw "zip has backslash separators: $($backslashes[0])" }
	$tops = @($names | ForEach-Object { ($_ -split '/')[0] } | Sort-Object -Unique)
	if ($tops.Count -ne 1 -or $tops[0] -ne 'Texturizer') {
		throw "zip must contain exactly one top-level Texturizer/ folder, found: $($tops -join ', ')"
	}
	# WoW finds the addon by the .toc named after its folder. If that entry is
	# missing the zip installs into a folder the client silently ignores.
	if ($names -notcontains 'Texturizer/Texturizer.toc') {
		throw "zip has no Texturizer/Texturizer.toc - WoW would ignore the folder entirely"
	}
	"zip:   $($names.Count) entries under $($tops[0])/, forward slashes ok"
} finally { $check.Dispose() }

$size = (Get-Item $zip).Length / 1KB
"`nBuilt: $zip"
"Size:  {0:N0} KB" -f $size
