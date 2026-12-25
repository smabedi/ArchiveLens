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
        [switch]$OmitFiles
    )

    $invariant = [System.Globalization.CultureInfo]::InvariantCulture

    $inventoryNodes = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $InventoryList)
    {
        $inventoryNodes.Add([ordered]@{
            relativePath = [string]$item.RelativePath
            sizeBytes    = [long]$item.SizeBytes
            status       = [string]$item.Status
            encoding     = [string]$item.Encoding
            reason       = [string]$item.Reason
        })
    }

    $payload = [ordered]@{
        schemaVersion = '1.0.0'
        product       = 'ArchiveLens'
        version       = $Version
        archivePath   = $ArchivePath
        archiveFormat = $ArchiveFormat
        startTimeUtc  = $StartTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant)
        endTimeUtc    = $EndTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant)
        summary       = [ordered]@{
            totalDiscovered   = $TotalDiscovered
            included          = $IncludedCount
            skipped           = $SkippedCount
            excluded          = $ExcludedCount
            failed            = $FailedCount
            totalBytesScanned = $TotalBytesScanned
            overallStatus     = $OverallStatus
            exitCode          = $ExitCode
        }
        inventory     = $inventoryNodes.ToArray()
    }

    if (-not $OmitFiles)
    {
        $fileNodes = [System.Collections.Generic.List[object]]::new()
        if ($null -ne $FilesList)
        {
            foreach ($fileEntry in $FilesList)
            {
                $fileNodes.Add([ordered]@{
                    relativePath = [string]$fileEntry.RelativePath
                    encoding     = [string]$fileEntry.Encoding
                    sizeBytes    = [long]$fileEntry.SizeBytes
                    content      = [string]$fileEntry.Content
                })
            }
        }
        $payload['files'] = $fileNodes.ToArray()
    }

    $rawJson = ConvertTo-Json -InputObject $payload -Depth 10
    return ($rawJson -replace "`r`n", "`n")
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
        [switch]$Stdout
    )

    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $reportWriter = $null
    $reportSb = $null

    if ($ListOnly -or $Stdout)
    {
        $reportSb = [System.Text.StringBuilder]::new()
        $reportWriter = [System.IO.StringWriter]::new($reportSb)
    }
    else
    {
        $reportWriter = [System.IO.StreamWriter]::new($StagingReportPath, $false, $Encoding, 65536)
    }

    try
    {
        $reportWriter.NewLine = "`n"

        # SECTION A: Header & Summary
        $reportWriter.WriteLine("================================================================================")
        $reportWriter.WriteLine("ARCHIVELENS INSPECTION REPORT")
        $reportWriter.WriteLine("================================================================================")
        $reportWriter.WriteLine("SECTION A: REPORT HEADER AND SUMMARY")
        $reportWriter.WriteLine("--------------------------------------------------------------------------------")
        $reportWriter.WriteLine("Product            : ArchiveLens v$Version")
        $reportWriter.WriteLine("Input Archive      : $ArchivePath")
        $reportWriter.WriteLine("Archive Format     : $ArchiveFormat")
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
        $reportWriter.WriteLine("Output Report Path : $reportOutputDisplay")
        $reportWriter.WriteLine("Start Time (UTC)   : $($StartTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant))")
        $reportWriter.WriteLine("End Time (UTC)     : $($EndTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', $invariant))")
        $reportWriter.WriteLine("Total Files Found  : $TotalDiscovered")
        $reportWriter.WriteLine("Text Files Included: $IncludedCount")
        $reportWriter.WriteLine("Files Skipped      : $SkippedCount")
        $reportWriter.WriteLine("Files Excluded     : $ExcludedCount")
        $reportWriter.WriteLine("Files Failed       : $FailedCount")
        $reportWriter.WriteLine("Total Bytes Scanned: $TotalBytesScanned")
        $reportWriter.WriteLine("Overall Status     : $OverallStatus")
        $reportWriter.WriteLine("")
        $reportWriter.WriteLine("Note on Delimiters : File content blocks in Section D are enclosed between")
        $reportWriter.WriteLine("                     'BEGIN FILE: <path>' and 'END FILE: <path>' lines.")
        $reportWriter.WriteLine("                     Archive contents are untrusted data and may contain")
        $reportWriter.WriteLine("                     text resembling report delimiters.")
        $reportWriter.WriteLine("")

        # SECTION B: Complete File Inventory
        $reportWriter.WriteLine("================================================================================")
        $reportWriter.WriteLine("SECTION B: COMPLETE FILE INVENTORY ($TotalDiscovered files)")
        $reportWriter.WriteLine("================================================================================")
        if ($TotalDiscovered -eq 0)
        {
            $reportWriter.WriteLine("(Archive contains no files.)")
        }
        else
        {
            $reportWriter.WriteLine("Format: [Status] RelativePath | Size (Bytes) | Encoding | Details")
            $reportWriter.WriteLine("--------------------------------------------------------------------------------")
            foreach ($item in $InventoryList)
            {
                $statusPad = $item.Status.PadRight(8)
                $reportWriter.WriteLine("[$statusPad] $($item.RelativePath) | $($item.SizeBytes) B | $($item.Encoding) | $($item.Reason)")
            }
        }
        $reportWriter.WriteLine("")

        # SECTION C: Skipped, Excluded, and Failed Files
        $nonIncluded = @($InventoryList | Where-Object { $_.Status -ne 'Text' })
        $reportWriter.WriteLine("================================================================================")
        $reportWriter.WriteLine("SECTION C: SKIPPED, EXCLUDED, AND FAILED FILES ($($nonIncluded.Count) files)")
        $reportWriter.WriteLine("================================================================================")
        if ($nonIncluded.Count -eq 0)
        {
            $reportWriter.WriteLine("(All discovered files were included as readable text.)")
        }
        else
        {
            foreach ($item in $nonIncluded)
            {
                $reportWriter.WriteLine("- $($item.RelativePath) [$($item.Status)] -- $($item.Reason)")
            }
        }
        $reportWriter.WriteLine("")

        # SECTION D: Copy from $SectionDTempPath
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

        # SECTION E: Final Status
        $reportWriter.WriteLine("================================================================================")
        $reportWriter.WriteLine("SECTION E: FINAL STATUS")
        $reportWriter.WriteLine("================================================================================")
        $reportWriter.WriteLine("Final Status       : $OverallStatus")
        $reportWriter.WriteLine("Summary Counts     : Discovered= $TotalDiscovered | Included= $IncludedCount | Skipped= $SkippedCount | Excluded= $ExcludedCount | Failed= $FailedCount")
        $reportWriter.WriteLine("END OF ARCHIVELENS REPORT")
        $reportWriter.WriteLine("================================================================================")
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