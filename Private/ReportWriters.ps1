function ConvertTo-ArchiveLensJsonReport
{
    <#
    .SYNOPSIS
    Serializes ArchiveLens inspection results into deterministic, RFC 8259 compliant UTF-8 JSON.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$ArchiveFormat,

        [Parameter(Mandatory = $true)]
        [DateTime]$StartTimeUtc,

        [Parameter(Mandatory = $true)]
        [DateTime]$EndTimeUtc,

        [Parameter(Mandatory = $true)]
        [int]$TotalDiscovered,

        [Parameter(Mandatory = $true)]
        [int]$IncludedCount,

        [Parameter(Mandatory = $true)]
        [int]$SkippedCount,

        [Parameter(Mandatory = $true)]
        [int]$ExcludedCount,

        [Parameter(Mandatory = $true)]
        [int]$FailedCount,

        [Parameter(Mandatory = $true)]
        [long]$TotalBytesScanned,

        [Parameter(Mandatory = $true)]
        [string]$OverallStatus,

        [Parameter(Mandatory = $true)]
        [int]$ExitCode,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[hashtable]]$InventoryList,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[hashtable]]$FilesList,

        [Parameter()]
        [switch]$OmitFiles,

        [Parameter()]
        [switch]$EstimateTokens,

        [Parameter()]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel = 'heuristic',

        [Parameter()]
        [long]$EstimatedContentTokens = 0L,

        [Parameter()]
        [switch]$SizeBasedEstimate,

        [Parameter()]
        [AllowNull()]
        [ref]$EstimatedTotalTokensRef,

        [Parameter()]
        [bool]$IsEncrypted = $false,

        [Parameter()]
        [AllowNull()]
        [hashtable]$GitHubSource = $null
    )

    $invariant = [System.Globalization.CultureInfo]::InvariantCulture

    $inventoryNodes = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $InventoryList)
    {
        $invNode = [ordered]@{
            relativePath = [string]$item.RelativePath
            sizeBytes    = [long]$item.SizeBytes
            status       = [string]$item.Status
            encoding     = [string]$item.Encoding
            reason       = [string]$item.Reason
        }
        if ($EstimateTokens)
        {
            $hasTokenVal = $item.ContainsKey('EstimatedTokens') -and $null -ne $item.EstimatedTokens
            $invNode['estimatedTokens'] = if ($item.Status -eq 'Text' -and $hasTokenVal) { [int]$item.EstimatedTokens } else { $null }
        }
        $inventoryNodes.Add($invNode)
    }

    $summaryNode = [ordered]@{
        totalDiscovered   = $TotalDiscovered
        included          = $IncludedCount
        skipped           = $SkippedCount
        excluded          = $ExcludedCount
        failed            = $FailedCount
        totalBytesScanned = $TotalBytesScanned
        overallStatus     = $OverallStatus
        exitCode          = $ExitCode
    }

    if ($EstimateTokens)
    {
        $summaryNode['tokenizerModel'] = $TokenizerModel
        $summaryNode['tokenEstimationMethod'] = if ($SizeBasedEstimate) { 'size-based' } else { 'content' }
        $summaryNode['estimatedContentTokens'] = [long]$EstimatedContentTokens
        $summaryNode['estimatedTotalTokens'] = 0L
    }

    $schemaVersion = if ($null -ne $GitHubSource) { '1.3.0' } else { '1.2.0' }

    $payload = [ordered]@{
        schemaVersion = $schemaVersion
        product       = 'ArchiveLens'
        version       = $Version
        archivePath   = $ArchivePath
        archiveFormat = $ArchiveFormat
        isEncrypted   = $IsEncrypted
    }

    if ($null -ne $GitHubSource)
    {
        $payload['source'] = [ordered]@{
            provider   = 'github'
            repository = [string]$GitHubSource.Repository
            url        = [string]$GitHubSource.NormalizedUrl
            ref        = $GitHubSource.Ref
        }
    }

    $payload['startTimeUtc'] = $StartTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant)
    $payload['endTimeUtc'] = $EndTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant)
    $payload['summary'] = $summaryNode
    $payload['inventory'] = $inventoryNodes.ToArray()

    if (-not $OmitFiles)
    {
        $fileNodes = [System.Collections.Generic.List[object]]::new()
        if ($null -ne $FilesList)
        {
            foreach ($fileEntry in $FilesList)
            {
                $fileNode = [ordered]@{
                    relativePath = [string]$fileEntry.RelativePath
                    encoding     = [string]$fileEntry.Encoding
                    sizeBytes    = [long]$fileEntry.SizeBytes
                }
                if ($EstimateTokens)
                {
                    $hasFileTokens = $fileEntry.ContainsKey('EstimatedTokens') -and $null -ne $fileEntry.EstimatedTokens
                    $fileNode['estimatedTokens'] = if ($hasFileTokens) { [int]$fileEntry.EstimatedTokens } else { 0 }
                }
                $fileNode['content'] = [string]$fileEntry.Content
                $fileNodes.Add($fileNode)
            }
        }
        $payload['files'] = $fileNodes.ToArray()
    }

    $rawJson = (ConvertTo-Json -InputObject $payload -Depth 10) -replace "`r`n", "`n"

    if ($EstimateTokens)
    {
        $baseTotalTokens = Measure-ArchiveLensTokenCount -Text $rawJson -TokenizerModel $TokenizerModel
        $finalTotalTokens = $baseTotalTokens

        # Update only the first occurrence (guaranteed to be inside the leading summary object)
        $keyToken = '"estimatedTotalTokens"'
        $keyIdx = $rawJson.IndexOf($keyToken, [System.StringComparison]::Ordinal)
        if ($keyIdx -ge 0)
        {
            $colonIdx = $rawJson.IndexOf(':', $keyIdx + $keyToken.Length)
            $zeroIdx = $rawJson.IndexOf('0', $colonIdx + 1)
            if ($zeroIdx -gt $colonIdx)
            {
                $linePrefix = $rawJson.Substring($keyIdx, $zeroIdx - $keyIdx)
                $placeholderTokens = Measure-ArchiveLensTokenCount -Text ($linePrefix + '0') -TokenizerModel $TokenizerModel

                for ($pass = 0; $pass -lt 2; $pass++)
                {
                    $candidateTokens = Measure-ArchiveLensTokenCount -Text ($linePrefix + $finalTotalTokens.ToString($invariant)) -TokenizerModel $TokenizerModel
                    $adjusted = $baseTotalTokens + ($candidateTokens - $placeholderTokens)
                    if ($adjusted -lt 1L) { $adjusted = 1L }
                    if ($adjusted -eq $finalTotalTokens) { break }
                    $finalTotalTokens = $adjusted
                }

                $rawJson = $rawJson.Substring(0, $zeroIdx) + $finalTotalTokens.ToString($invariant) + $rawJson.Substring($zeroIdx + 1)
            }
        }

        if ($null -ne $EstimatedTotalTokensRef)
        {
            $EstimatedTotalTokensRef.Value = [long]$finalTotalTokens
        }
    }

    return $rawJson
}

function Write-ArchiveLensTextReport
{
    <#
    .SYNOPSIS
    Renders the deterministic 5-section ArchiveLens text report to disk staging, console host, or stdout string.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$ArchiveFormat,

        [Parameter()]
        [AllowNull()]
        [string]$ResolvedOutputPath,

        [Parameter(Mandatory = $true)]
        [DateTime]$StartTimeUtc,

        [Parameter(Mandatory = $true)]
        [DateTime]$EndTimeUtc,

        [Parameter(Mandatory = $true)]
        [int]$TotalDiscovered,

        [Parameter(Mandatory = $true)]
        [int]$IncludedCount,

        [Parameter(Mandatory = $true)]
        [int]$SkippedCount,

        [Parameter(Mandatory = $true)]
        [int]$ExcludedCount,

        [Parameter(Mandatory = $true)]
        [int]$FailedCount,

        [Parameter(Mandatory = $true)]
        [long]$TotalBytesScanned,

        [Parameter(Mandatory = $true)]
        [string]$OverallStatus,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[hashtable]]$InventoryList,

        [Parameter()]
        [AllowNull()]
        [string]$SectionDTempPath,

        [Parameter()]
        [AllowNull()]
        [string]$StagingReportPath,

        [Parameter(Mandatory = $true)]
        [System.Text.Encoding]$Encoding,

        [Parameter()]
        [switch]$ListOnly,

        [Parameter()]
        [switch]$SaveReport,

        [Parameter()]
        [switch]$Stdout,

        [Parameter()]
        [switch]$EstimateTokens,

        [Parameter()]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel = 'heuristic',

        [Parameter()]
        [long]$EstimatedContentTokens = 0L,

        [Parameter()]
        [long]$SectionDFramingTokens = 0L,

        [Parameter()]
        [switch]$SizeBasedEstimate,

        [Parameter()]
        [AllowNull()]
        [ref]$EstimatedTotalTokensRef,

        [Parameter()]
        [bool]$IsEncrypted = $false,

        [Parameter()]
        [bool]$WasDecrypted = $false,

        [Parameter()]
        [AllowNull()]
        [hashtable]$GitHubSource = $null
    )

    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $reportTokensPlaceholder = '__ARCHIVELENS_REPORT_TOKENS_PLACEHOLDER__'

    # 1. Render Sections A, B, and C in memory (compact metadata & inventory)
    $secABCSb = [System.Text.StringBuilder]::new()
    $secABCWriter = [System.IO.StringWriter]::new($secABCSb)
    try
    {
        $secABCWriter.NewLine = "`n"

        # SECTION A: Header & Summary
        $secABCWriter.WriteLine("================================================================================")
        $secABCWriter.WriteLine("ARCHIVELENS INSPECTION REPORT")
        $secABCWriter.WriteLine("================================================================================")
        $secABCWriter.WriteLine("SECTION A: REPORT HEADER AND SUMMARY")
        $secABCWriter.WriteLine("--------------------------------------------------------------------------------")
        $secABCWriter.WriteLine("Product            : ArchiveLens v$Version")
        if ($null -ne $GitHubSource)
        {
            $secABCWriter.WriteLine("Source Repository  : $($GitHubSource.Repository)")
            $secABCWriter.WriteLine("Source URL         : $($GitHubSource.NormalizedUrl)")
            if (-not [string]::IsNullOrWhiteSpace($GitHubSource.Ref))
            {
                $secABCWriter.WriteLine("Git Ref            : $($GitHubSource.Ref)")
            }
        }
        else
        {
            $secABCWriter.WriteLine("Input Archive      : $ArchivePath")
        }
        $secABCWriter.WriteLine("Archive Format     : $ArchiveFormat")
        if ($IsEncrypted)
        {
            $encryptionDisplay = if ($WasDecrypted)
            {
                'Encrypted (Decrypted successfully)'
            }
            else
            {
                'Encrypted (Metadata only; not decrypted)'
            }
            $secABCWriter.WriteLine("Encryption         : $encryptionDisplay")
        }
        $reportOutputDisplay = if ($Stdout)
        {
            '(stdout)'
        }
        elseif ($ListOnly -and -not $SaveReport)
        {
            '(Console Only - Not Saved)'
        }
        else
        {
            $ResolvedOutputPath
        }
        $secABCWriter.WriteLine("Output Report Path : $reportOutputDisplay")
        $secABCWriter.WriteLine("Start Time (UTC)   : $($StartTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant))")
        $secABCWriter.WriteLine("End Time (UTC)     : $($EndTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant))")
        $secABCWriter.WriteLine("Total Files Found  : $TotalDiscovered")
        $secABCWriter.WriteLine("Text Files Included: $IncludedCount")
        $secABCWriter.WriteLine("Files Skipped      : $SkippedCount")
        $secABCWriter.WriteLine("Files Excluded     : $ExcludedCount")
        $secABCWriter.WriteLine("Files Failed       : $FailedCount")
        $secABCWriter.WriteLine("Total Bytes Scanned: $TotalBytesScanned")
        $secABCWriter.WriteLine("Overall Status     : $OverallStatus")
        if ($EstimateTokens)
        {
            $profileQualifier = if ($SizeBasedEstimate) { 'heuristic, size-based' } else { 'heuristic' }
            $secABCWriter.WriteLine("Tokenizer Profile          : $TokenizerModel ($profileQualifier)")
            $secABCWriter.WriteLine("Estimated Tokens (Content) : ~$EstimatedContentTokens tokens")
            $secABCWriter.WriteLine("Estimated Tokens (Report)  : ~$reportTokensPlaceholder tokens")
        }
        $secABCWriter.WriteLine("")
        $secABCWriter.WriteLine("Note on Delimiters : File content blocks in Section D are enclosed between")
        $secABCWriter.WriteLine("                     'BEGIN FILE: <path>' and 'END FILE: <path>' lines.")
        $secABCWriter.WriteLine("                     Archive contents are untrusted data and may contain")
        $secABCWriter.WriteLine("                     text resembling report delimiters.")
        $secABCWriter.WriteLine("")

        # SECTION B: Complete File Inventory
        $secABCWriter.WriteLine("================================================================================")
        $secABCWriter.WriteLine("SECTION B: COMPLETE FILE INVENTORY ($TotalDiscovered files)")
        $secABCWriter.WriteLine("================================================================================")
        if ($TotalDiscovered -eq 0)
        {
            $secABCWriter.WriteLine("(Archive contains no files.)")
        }
        else
        {
            if ($EstimateTokens)
            {
                $secABCWriter.WriteLine("Format: [Status] RelativePath | Size (Bytes) | Tokens | Encoding | Details")
            }
            else
            {
                $secABCWriter.WriteLine("Format: [Status] RelativePath | Size (Bytes) | Encoding | Details")
            }
            $secABCWriter.WriteLine("--------------------------------------------------------------------------------")
            foreach ($item in $InventoryList)
            {
                $statusPad = $item.Status.PadRight(8)
                if ($EstimateTokens)
                {
                    $hasTokenVal = $item.ContainsKey('EstimatedTokens') -and $null -ne $item.EstimatedTokens
                    $tokenDisplay = if ($item.Status -eq 'Text' -and $hasTokenVal) { "~$($item.EstimatedTokens)" } else { '-' }
                    $secABCWriter.WriteLine("[$statusPad] $($item.RelativePath) | $($item.SizeBytes) B | $tokenDisplay | $($item.Encoding) | $($item.Reason)")
                }
                else
                {
                    $secABCWriter.WriteLine("[$statusPad] $($item.RelativePath) | $($item.SizeBytes) B | $($item.Encoding) | $($item.Reason)")
                }
            }
        }
        $secABCWriter.WriteLine("")

        # SECTION C: Skipped, Excluded, and Failed Files
        $nonIncluded = @($InventoryList | Where-Object { $_.Status -ne 'Text' })
        $secABCWriter.WriteLine("================================================================================")
        $secABCWriter.WriteLine("SECTION C: SKIPPED, EXCLUDED, AND FAILED FILES ($($nonIncluded.Count) files)")
        $secABCWriter.WriteLine("================================================================================")
        if ($nonIncluded.Count -eq 0)
        {
            $secABCWriter.WriteLine("(All discovered files were included as readable text.)")
        }
        else
        {
            foreach ($item in $nonIncluded)
            {
                $secABCWriter.WriteLine("- $($item.RelativePath) [$($item.Status)] -- $($item.Reason)")
            }
        }
        $secABCWriter.WriteLine("")
    }
    finally
    {
        $secABCWriter.Dispose()
    }

    # 2. Render Section E in memory
    $secESb = [System.Text.StringBuilder]::new()
    $secEWriter = [System.IO.StringWriter]::new($secESb)
    try
    {
        $secEWriter.NewLine = "`n"
        $secEWriter.WriteLine("================================================================================")
        $secEWriter.WriteLine("SECTION E: FINAL STATUS")
        $secEWriter.WriteLine("================================================================================")
        $secEWriter.WriteLine("Final Status       : $OverallStatus")
        $secEWriter.WriteLine("Summary Counts     : Discovered= $TotalDiscovered | Included= $IncludedCount | Skipped= $SkippedCount | Excluded= $ExcludedCount | Failed= $FailedCount")
        $secEWriter.WriteLine("END OF ARCHIVELENS REPORT")
        $secEWriter.WriteLine("================================================================================")
    }
    finally
    {
        $secEWriter.Dispose()
    }

    $secABCText = $secABCSb.ToString()
    $secEText = $secESb.ToString()

    # 3. Compute exact full-report token estimate without buffering Section D into RAM
    if ($EstimateTokens)
    {
        $secABCWithZero = $secABCText.Replace($reportTokensPlaceholder, '0')
        $metaTokens = (Measure-ArchiveLensTokenCount -Text $secABCWithZero -TokenizerModel $TokenizerModel) +
                (Measure-ArchiveLensTokenCount -Text $secEText -TokenizerModel $TokenizerModel)
        $sectionDTokens = if ($ListOnly) { 0L } else { $SectionDFramingTokens + $EstimatedContentTokens }

        $baseTotalTokens = $metaTokens + $sectionDTokens
        $placeholderLine = "Estimated Tokens (Report)  : ~0 tokens"
        $placeholderTokens = Measure-ArchiveLensTokenCount -Text $placeholderLine -TokenizerModel $TokenizerModel

        $finalTotalTokens = $baseTotalTokens
        for ($pass = 0; $pass -lt 2; $pass++)
        {
            $candidateLine = "Estimated Tokens (Report)  : ~$($finalTotalTokens.ToString($invariant)) tokens"
            $candidateTokens = Measure-ArchiveLensTokenCount -Text $candidateLine -TokenizerModel $TokenizerModel
            $adjusted = $baseTotalTokens + ($candidateTokens - $placeholderTokens)
            if ($adjusted -lt 1L) { $adjusted = 1L }
            if ($adjusted -eq $finalTotalTokens) { break }
            $finalTotalTokens = $adjusted
        }

        $secABCText = $secABCText.Replace($reportTokensPlaceholder, $finalTotalTokens.ToString($invariant))
        if ($null -ne $EstimatedTotalTokensRef)
        {
            $EstimatedTotalTokensRef.Value = [long]$finalTotalTokens
        }
    }

    # 4. Stream combined sections to stdout string, console host, or disk staging file
    $reportWriter = $null
    $reportSb = $null

    if ($ListOnly -or $Stdout)
    {
        $reportSb = [System.Text.StringBuilder]::new($secABCText.Length + $secEText.Length)
        $reportWriter = [System.IO.StringWriter]::new($reportSb)
    }
    else
    {
        $reportWriter = [System.IO.StreamWriter]::new($StagingReportPath, $false, $Encoding, 65536)
    }

    try
    {
        $reportWriter.NewLine = "`n"
        $reportWriter.Write($secABCText)

        if (-not $ListOnly)
        {
            $reportWriter.Flush()
            $secDReader = [System.IO.StreamReader]::new($SectionDTempPath, $Encoding)
            try
            {
                $charBuf = New-Object char[] 65536
                while (($charsRead = $secDReader.Read($charBuf, 0, $charBuf.Length)) -gt 0)
                {
                    $reportWriter.Write($charBuf, 0, $charsRead)
                }
            }
            finally
            {
                $secDReader.Dispose()
            }
        }

        $reportWriter.Write($secEText)
    }
    finally
    {
        $reportWriter.Dispose()
    }

    if ($Stdout)
    {
        return $reportSb.ToString()
    }

    if ($ListOnly)
    {
        $outStr = $reportSb.ToString()
        $outStr -split "`n" | ForEach-Object { Write-Host $_.TrimEnd("`r") }
        if ($SaveReport)
        {
            [System.IO.File]::WriteAllText($StagingReportPath, $outStr, $Encoding)
        }
    }
}