#Requires -Version 7.0
# richhtml assertions: the target Description equals the source Description character for character, once the
# rewrites the migration is meant to make are reversed (attachment url, mention id, organisation and project).
# #3427: then migrates the same items with each embedded-HTML tool turned off (config-linkoff.json, config-imagesoff.json)
# and checks the disabled tool did nothing, the other still ran, and the run warned. -BuildOutput runs another build.
# The proof passes each project's pool name; run alone, the defaults are the names in config.json.
param([string]$OutFile, [string]$BuildOutput, [string]$Src = "amte2e-3271b-html-src", [string]$Tgt = "amte2e-3271b-html-tgt",
    [string]$TgtLinkOff = "amte2e-3427-linkoff-tgt", [string]$TgtImagesOff = "amte2e-3427-imagesoff-tgt")
$ErrorActionPreference = "Stop"
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAssert.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2ESeed.psm1") -Force
Import-Module (Join-Path $PSScriptRoot "..\..\E2EAzDo.psm1") -Force
$s = Read-E2EState $PSScriptRoot
$r = @()

$srcWi = Invoke-E2ERest "_apis/wit/workitems/$($s.item)" -Org nkdagility-adomt-source
$source = $srcWi.fields.'System.Description'
# Not a pass/fail check: the service normalises HTML when it saves it (#3273), so this records how much.
"INFO service normalised the Description on save: sent $($s.sent.Length), stored $($source.Length) UTF-16 units"

$wi = Find-E2ETargetItem -Project $Tgt -SourceId $s.item
$other = Find-E2ETargetItem -Project $Tgt -SourceId $s.other
if (-not $wi -or -not $other) { $r += New-E2EResult "items migrated" $false "item $($null -ne $wi), mention target $($null -ne $other)"; exit (Write-E2EResults $r $OutFile) }
$target = $wi.fields.'System.Description'

# The service stores an attachment url with the project id added, so the source url to compare with is read from the source value.
$attachment = 'https://dev\.azure\.com/nkdagility-adomt-(source|target)/([^"/]+/)?_apis/wit/attachments/(?<id>[0-9a-fA-F-]{36})(\?fileName=[^"]*)?'
$sourceImg = [regex]::Match($source, $attachment).Value
$targetImg = [regex]::Match($target, $attachment)
# The target image must be a target attachment that serves the seeded bytes, not just any url.
$imageOk = $false
$imageEvidence = "target img: $($targetImg.Value)"
if ($targetImg.Success -and $targetImg.Groups[1].Value -eq 'target') {
    try { $got = Get-E2EAttachmentBytes ([System.Net.WebUtility]::HtmlDecode($targetImg.Value)) }
    catch { $got = $null; $imageEvidence += "; download failed: $($_.Exception.Message)" }
    $want = [Convert]::FromBase64String("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")
    $imageOk = $null -ne $got -and [Linq.Enumerable]::SequenceEqual([byte[]]$got, [byte[]]$want)
}
$r += New-E2EResult "image is a target attachment with the seeded bytes" $imageOk $imageEvidence
$mentionUrl = "https://dev.azure.com/nkdagility-adomt-target/$Tgt/_workitems/edit/$($other.id)/"
$r += New-E2EResult "mention points at the target organisation, project and item" ($target.Contains("href=""$mentionUrl""")) $mentionUrl

$normalised = if ($imageOk) { $target.Replace($targetImg.Value, $sourceImg) } else { $target }
$normalised = $normalised.Replace($mentionUrl, "https://dev.azure.com/nkdagility-adomt-source/$Src/_workitems/edit/$($s.other)/").Replace("#$($other.id)<", "#$($s.other)<")

$same = [string]::Equals($normalised, $source, [StringComparison]::Ordinal)
$evidence = "source $($source.Length), target $($target.Length), normalised $($normalised.Length) UTF-16 units"
if (-not $same) {
    $i = 0; while ($i -lt [Math]::Min($source.Length, $normalised.Length) -and $source[$i] -ceq $normalised[$i]) { $i++ }
    $from = [Math]::Max(0, $i - 30)
    $evidence += "; first difference at $i. source: '$($source.Substring($from, [Math]::Min(80, $source.Length - $from)))' target: '$($normalised.Substring($from, [Math]::Min(80, $normalised.Length - $from)))'"
    Set-Content (Join-Path $PSScriptRoot "source.local.html") $source -NoNewline
    Set-Content (Join-Path $PSScriptRoot "target.local.html") $target -NoNewline
}
$r += New-E2EResult "Description arrives exactly (apart from the intended rewrites)" $same $evidence

# #3427: each tool's own Enabled: false must stop it, and the run must say what stays pointing at the source.
$harness = Join-Path $PSScriptRoot "..\..\Invoke-MigrationE2E.ps1"
foreach ($case in @(
        @{ File = "config-linkoff.json"; Label = "amte2e-3427-linkoff-tgt"; Tgt = $TgtLinkOff; Off = "links"; Warning = "Embedded mention links will not be fixed" },
        @{ File = "config-imagesoff.json"; Label = "amte2e-3427-imagesoff-tgt"; Tgt = $TgtImagesOff; Off = "images"; Warning = "Embedded images will not be migrated" })) {
    $vcfg = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3427-$($case.Tgt).json"
    $text = (Get-Content (Join-Path $PSScriptRoot $case.File) -Raw).Replace($case.Label, $case.Tgt)
    $text = $text.Replace("amte2e-3271b-html-src", $Src)
    Set-Content $vcfg $text -Encoding utf8
    $dir = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3427-$($case.Off)-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $build = if ($BuildOutput) { @("-BuildOutput", $BuildOutput) } else { @() }
    $null = @(pwsh -NoProfile -File $harness -Config $vcfg -LogDirectory $dir -Item 3427 @build 2>&1)
    $code = $LASTEXITCODE
    $log = (@(Get-ChildItem $dir -Recurse -File -Filter *.log | Get-Content) -join "`n")
    $r += New-E2EResult "$($case.File): exit code 0" ($code -eq 0) "exit $code, logs $dir"
    $r += New-E2EResult "$($case.File): run starts with the warning" ($log.Contains($case.Warning)) $case.Warning
    $vwi = Find-E2ETargetItem -Project $case.Tgt -SourceId $s.item
    if (-not $vwi) { $r += New-E2EResult "$($case.File): item migrated" $false "not found in $($case.Tgt)"; continue }
    $vt = $vwi.fields.'System.Description'
    $vimg = [regex]::Match($vt, $attachment)
    $imgAtTarget = $vimg.Success -and $vimg.Groups[1].Value -eq 'target'
    $mentionAtSource = $vt.Contains("nkdagility-adomt-source/") -and $vt.Contains("_workitems/edit/$($s.other)/")
    if ($case.Off -eq "links") {
        $r += New-E2EResult "$($case.File): no mention-link fixing logged" (-not $log.Contains("Fixing embedded mention links")) "log searched for 'Fixing embedded mention links'"
        $r += New-E2EResult "$($case.File): mention still points at the source" $mentionAtSource "mention to source item $($s.other)"
        $r += New-E2EResult "$($case.File): image still fixed" $imgAtTarget "img: $($vimg.Value)"
    }
    else {
        $r += New-E2EResult "$($case.File): no embedded-image fixing logged, so no image was downloaded or uploaded" (-not $log.Contains("EmbededImagesRepairEnricher: Fixing HTML")) "log searched for 'EmbededImagesRepairEnricher: Fixing HTML'"
        $r += New-E2EResult "$($case.File): image still points at the source" ($vimg.Success -and $vimg.Groups[1].Value -eq 'source') "img: $($vimg.Value)"
        $r += New-E2EResult "$($case.File): mention still fixed" (-not $mentionAtSource) "mention to source item $($s.other) present: $mentionAtSource"
    }
}

# #3427: TfsWorkItemOverwriteProcessor over the images-off target, now with the images tool on and the link tool off.
# The image left at the source must be fixed, and the run must warn only about mention links: a processor that read
# the wrong tool's Enabled would leave the image at the source or warn about images.
$ocfg = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3427-overwrite-$TgtImagesOff.json"
(Get-Content (Join-Path $PSScriptRoot "config-overwrite.json") -Raw).Replace("amte2e-3427-imagesoff-tgt", $TgtImagesOff).Replace("amte2e-3271b-html-src", $Src) | Set-Content $ocfg -Encoding utf8
$odir = Join-Path ([IO.Path]::GetTempPath()) "amte2e-3427-overwrite-$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
$build = if ($BuildOutput) { @("-BuildOutput", $BuildOutput) } else { @() }
$null = @(pwsh -NoProfile -File $harness -Config $ocfg -LogDirectory $odir -Item 3427 @build 2>&1)
$ocode = $LASTEXITCODE
$olog = (@(Get-ChildItem $odir -Recurse -File -Filter *.log | Get-Content) -join "`n")
$r += New-E2EResult "config-overwrite.json: exit code 0" ($ocode -eq 0) "exit $ocode, logs $odir"
$r += New-E2EResult "config-overwrite.json: warns that mention links will not be fixed" ($olog.Contains("Embedded mention links will not be fixed")) "log searched"
$r += New-E2EResult "config-overwrite.json: no images warning, the images tool is on" (-not $olog.Contains("Embedded images will not be migrated")) "log searched"
$owi = Find-E2ETargetItem -Project $TgtImagesOff -SourceId $s.item
$oimg = if ($owi) { [regex]::Match($owi.fields.'System.Description', $attachment) } else { $null }
$r += New-E2EResult "config-overwrite.json: image now a target attachment" ($oimg -and $oimg.Success -and $oimg.Groups[1].Value -eq 'target') "img: $(if ($oimg) { $oimg.Value })"
exit (Write-E2EResults $r $OutFile)
