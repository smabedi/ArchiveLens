function ConvertTo-ArchiveLensSecureString
{
    <#
    .SYNOPSIS
    Converts a plaintext string into a read-only SecureString identically on Windows PowerShell 5.1 and PowerShell 7+.
    Returns $null when the input is null or empty.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Plaintext
    )

    if ([string]::IsNullOrEmpty($Plaintext))
    {
        return $null
    }

    $secure = [System.Security.SecureString]::new()
    try
    {
        for ($i = 0; $i -lt $Plaintext.Length; $i++)
        {
            $secure.AppendChar($Plaintext[$i])
        }
        $secure.MakeReadOnly()
        return $secure
    }
    catch
    {
        $secure.Dispose()
        throw
    }
}

function Invoke-WithUnprotectedSecret
{
    <#
    .SYNOPSIS
    Marshals a SecureString into a temporary plaintext string for the minimal lifetime of $Action
    and deterministically zeroes and frees the unmanaged BSTR buffer in a finally block.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$Secret,

        [Parameter(Mandatory = $true)]
        [scriptblock]$Action
    )

    if ($null -eq $Secret -or $Secret.Length -eq 0)
    {
        return (& $Action $null)
    }

    $bstr = [IntPtr]::Zero
    $plaintext = $null
    try
    {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secret)
        $plaintext = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
        return (& $Action $plaintext)
    }
    finally
    {
        $plaintext = $null
        if ($bstr -ne [IntPtr]::Zero)
        {
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
            $bstr = [IntPtr]::Zero
        }
    }
}

function Resolve-ArchiveLensSecret
{
    <#
    .SYNOPSIS
    Resolves a secret following strict precedence:
      1. SecureString parameter (e.g., -Password or -GitHubToken)
      2. Plaintext string parameter (e.g., -PasswordPlaintext or -GitHubTokenPlaintext) — immediately converted to SecureString
      3. Environment variable(s) in order (default: ARCHIVELENS_PASSWORD) — immediately converted to SecureString
      4. None supplied (returns HasSecret = $false)
    Tracks OwnsSecret so caller-provided SecureString instances are never disposed by ArchiveLens.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$SecureSecret = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$PlaintextSecret = $null,

        [Parameter()]
        [string]$EnvironmentVariableName = 'ARCHIVELENS_PASSWORD',

        [Parameter()]
        [AllowNull()]
        [string[]]$EnvironmentVariableNames = $null,

        [Parameter()]
        [string]$SecretLabel = 'password',

        [Parameter()]
        [string]$SecureParameterName = '-Password'
    )

    if ($null -ne $SecureSecret -and $SecureSecret.Length -gt 0)
    {
        if (-not [string]::IsNullOrEmpty($PlaintextSecret))
        {
            Write-Verbose "Multiple $SecretLabel parameters supplied; using $SecureParameterName (SecureString) per precedence order."
        }

        return @{
            Secret              = $SecureSecret
            Source              = 'ParameterSecure'
            EnvironmentVariable = $null
            OwnsSecret          = $false
            HasSecret           = $true
        }
    }

    if (-not [string]::IsNullOrEmpty($PlaintextSecret))
    {
        $converted = ConvertTo-ArchiveLensSecureString -Plaintext $PlaintextSecret
        return @{
            Secret              = $converted
            Source              = 'ParameterPlaintext'
            EnvironmentVariable = $null
            OwnsSecret          = $true
            HasSecret           = ($null -ne $converted)
        }
    }

    $envCandidates = if ($null -ne $EnvironmentVariableNames -and $EnvironmentVariableNames.Count -gt 0)
    {
        $EnvironmentVariableNames
    }
    elseif (-not [string]::IsNullOrWhiteSpace($EnvironmentVariableName))
    {
        @($EnvironmentVariableName)
    }
    else
    {
        @()
    }

    foreach ($envVarName in $envCandidates)
    {
        if ([string]::IsNullOrWhiteSpace($envVarName))
        {
            continue
        }

        $envValue = $null
        try
        {
            $envValue = [Environment]::GetEnvironmentVariable($envVarName)
            if (-not [string]::IsNullOrEmpty($envValue))
            {
                $convertedEnv = ConvertTo-ArchiveLensSecureString -Plaintext $envValue
                return @{
                    Secret              = $convertedEnv
                    Source              = 'Environment'
                    EnvironmentVariable = $envVarName
                    OwnsSecret          = $true
                    HasSecret           = ($null -ne $convertedEnv)
                }
            }
        }
        finally
        {
            $envValue = $null
        }
    }

    return @{
        Secret              = $null
        Source              = 'None'
        EnvironmentVariable = $null
        OwnsSecret          = $false
        HasSecret           = $false
    }
}

function Clear-ArchiveLensSecretHandle
{
    <#
    .SYNOPSIS
    Disposes a resolved secret handle only when ArchiveLens allocated the underlying SecureString.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [hashtable]$SecretHandle
    )

    if ($null -eq $SecretHandle)
    {
        return
    }

    if ($SecretHandle.OwnsSecret -and $null -ne $SecretHandle.Secret)
    {
        try
        {
            $SecretHandle.Secret.Dispose()
        }
        catch
        {
            # Ignore already-disposed SecureString
        }
    }

    $SecretHandle.Secret = $null
    $SecretHandle.HasSecret = $false
}

function Test-ArchiveLensInteractiveAllowed
{
    <#
    .SYNOPSIS
    Determines whether interactive credential prompting is safe (not suppressed by -NoInteractive,
    stdin is attached to a console, and stdout will not be polluted when redirected in -Stdout mode).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [bool]$NoInteractive,

        [Parameter()]
        [bool]$IsStdoutMode = $false
    )

    if ($NoInteractive)
    {
        return $false
    }

    try
    {
        if ([Console]::IsInputRedirected)
        {
            return $false
        }
        if ($IsStdoutMode -and [Console]::IsOutputRedirected)
        {
            return $false
        }
    }
    catch
    {
        return $false
    }

    return $true
}

function Read-ArchiveLensSecretInteractive
{
    <#
    .SYNOPSIS
    Prompts interactively for a masked SecureString secret using Read-Host -AsSecureString.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prompt
    )

    return (Read-Host -AsSecureString -Prompt $Prompt)
}

function Remove-ArchiveLensSensitiveText
{
    <#
    .SYNOPSIS
    Scrubs raw secret substrings, 7-Zip -p<password> echoes, Authorization headers, GitHub PAT patterns,
    and signed download query tokens from captured tool/HTTP output so credentials never leak into exceptions or logs.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$SecretValue = $null
    )

    if ([string]::IsNullOrEmpty($Text))
    {
        return ''
    }

    $scrubbed = $Text
    if (-not [string]::IsNullOrEmpty($SecretValue))
    {
        $scrubbed = $scrubbed.Replace($SecretValue, '[REDACTED]')
    }

    # Scrub any echoed 7-Zip -p<password> argument while preserving -p- (no-password flag)
    $scrubbed = [regex]::Replace($scrubbed, '(?<=^|\s)"-p(?!-"(?:\s|$))[^"\r\n]+"', '"-p[REDACTED]"')
    $scrubbed = [regex]::Replace($scrubbed, '(?<=^|\s)-p(?!-(?:\s|$))\S+', '-p[REDACTED]')

    # Scrub Authorization/PRIVATE-TOKEN/JOB-TOKEN headers, GitHub/GitLab PAT formats, and signed query tokens
    $scrubbed = [regex]::Replace($scrubbed, '(?i)(Authorization\s*:\s*(?:Bearer|token)\s+)\S+', '$1[REDACTED]')
    $scrubbed = [regex]::Replace($scrubbed, '(?i)((?:PRIVATE-TOKEN|JOB-TOKEN)\s*:\s*)\S+', '$1[REDACTED]')
    $scrubbed = [regex]::Replace($scrubbed, '\b(?:gh[pousr]_[A-Za-z0-9_]{20,}|github_pat_[A-Za-z0-9_]{20,}|gl(?:pat|oas|rt|dt|ft|im)-[A-Za-z0-9_-]{15,})\b', '[REDACTED]')
    $scrubbed = [regex]::Replace($scrubbed, '(?i)([?&](?:token|access_token|private_token|sig|signature)=)[^&\s"''<>]+', '$1[REDACTED]')
    $scrubbed = [regex]::Replace($scrubbed, '(?i)(https?://)[^/@\s]+@', '$1[REDACTED]@')

    return $scrubbed
}