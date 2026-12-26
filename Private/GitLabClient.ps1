function Test-GitLabRepositoryUrl
{
    <#
    .SYNOPSIS
    Determines whether an -ArchivePath value targets a GitLab (gitlab.com) or Hamgit (hamgit.ir) repository URL
    or scheme-less shorthand rather than a local filesystem path.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$InputPath
    )

    if ([string]::IsNullOrWhiteSpace($InputPath))
    {
        return $false
    }

    $trimmed = $InputPath.Trim().Trim('"').Trim("'")
    if ([string]::IsNullOrWhiteSpace($trimmed))
    {
        return $false
    }

    # Explicit scheme targeting gitlab.com or hamgit.ir (including non-HTTPS/embedded-cred attempts so validator rejects them cleanly)
    if ($trimmed -match '^(?i)[A-Za-z][A-Za-z0-9+.-]*://(?:[^/\s@]+@)?(?:www\.)?(?:gitlab\.com|hamgit\.ir)(?::\d+)?(?:/|$|\?|#)')
    {
        return $true
    }

    # Scheme-less gitlab.com/ or hamgit.ir/ shorthand (unless a literal local file or folder exists at that path)
    if ($trimmed -match '^(?i)(?:[^\\/\s]+@)?(?:www\.)?(?:gitlab\.com|hamgit\.ir)/')
    {
        if (Test-Path -LiteralPath $trimmed)
        {
            return $false
        }
        return $true
    }

    return $false
}

function ConvertFrom-GitLabRepositoryUrl
{
    <#
    .SYNOPSIS
    Strictly validates and normalizes a GitLab (gitlab.com) or Hamgit (hamgit.ir) repository URL into provider,
    namespace/project path (including nested subgroups), optional git ref, normalized display URL, and REST API v4 archive URL.
    Enforces HTTPS-only, host allowlisting, no embedded credentials, and safe path/ref segments.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryUrl
    )

    $trimmed = $RepositoryUrl.Trim().Trim('"').Trim("'")
    if ([string]::IsNullOrWhiteSpace($trimmed))
    {
        throw [System.ArgumentException]::new('Repository URL cannot be empty or whitespace.')
    }

    # 1. Reject scheme-less embedded credentials before normalization without echoing the secret
    if ($trimmed -match '^(?i)[^\\/\s]+@(?:www\.)?(?:gitlab\.com|hamgit\.ir)/')
    {
        throw [System.Security.SecurityException]::new(
            'Security violation: Embedded credentials in repository URLs (user:pass@host) are not allowed. Use -GitToken, environment variables (GITLAB_TOKEN, GL_TOKEN, HAMGIT_TOKEN), or GitLab CLI (glab auth login) instead.'
        )
    }

    # 2. Prepend https:// for scheme-less gitlab.com/... or hamgit.ir/... shorthand
    $candidate = $trimmed
    if ($candidate -match '^(?i)(?:www\.)?(?:gitlab\.com|hamgit\.ir)/')
    {
        $candidate = "https://$candidate"
    }

    [System.Uri]$uri = $null
    if (-not [System.Uri]::TryCreate($candidate, [System.UriKind]::Absolute, [ref]$uri))
    {
        $safeInput = Remove-ArchiveLensSensitiveText -Text $trimmed
        throw [System.ArgumentException]::new(
            "Invalid GitLab/Hamgit repository URL '$safeInput'. Expected format: https://gitlab.com/<group>/<project> or https://hamgit.ir/<group>/<project>/-/tree/<ref>."
        )
    }

    # 3. Enforce HTTPS-only, no embedded UserInfo, default port 443, and strict host allowlist
    if (-not [string]::IsNullOrEmpty($uri.UserInfo))
    {
        throw [System.Security.SecurityException]::new(
            'Security violation: Embedded credentials in repository URLs (user:pass@host) are not allowed. Use -GitToken, environment variables (GITLAB_TOKEN, GL_TOKEN, HAMGIT_TOKEN), or GitLab CLI (glab auth login) instead.'
        )
    }

    if (-not [string]::Equals($uri.Scheme, 'https', [System.StringComparison]::OrdinalIgnoreCase))
    {
        throw [System.Security.SecurityException]::new(
            "Security violation: Only HTTPS repository URLs are supported (received scheme '$($uri.Scheme)'). Use https://gitlab.com/<group>/<project> or https://hamgit.ir/<group>/<project>."
        )
    }

    $hostLower = $uri.Host.ToLowerInvariant()
    $provider = $null
    $providerDisplay = $null
    $apiHost = $null
    $envVarNames = $null
    $tempPrefix = $null

    if ($hostLower -eq 'gitlab.com' -or $hostLower -eq 'www.gitlab.com')
    {
        $provider = 'gitlab'
        $providerDisplay = 'GitLab'
        $apiHost = 'gitlab.com'
        $envVarNames = @('GITLAB_TOKEN', 'GL_TOKEN')
        $tempPrefix = 'ArchiveLens_GitLab_'
    }
    elseif ($hostLower -eq 'hamgit.ir' -or $hostLower -eq 'www.hamgit.ir')
    {
        $provider = 'hamgit'
        $providerDisplay = 'Hamgit'
        $apiHost = 'hamgit.ir'
        $envVarNames = @('HAMGIT_TOKEN', 'GITLAB_TOKEN', 'GL_TOKEN')
        $tempPrefix = 'ArchiveLens_Hamgit_'
    }
    else
    {
        throw [System.Security.SecurityException]::new(
            "Security violation: Remote URLs are restricted strictly to github.com, gitlab.com, and hamgit.ir (received host '$($uri.Host)'). ArchiveLens will not connect or send credentials to untrusted hosts."
        )
    }

    if (-not $uri.IsDefaultPort)
    {
        throw [System.Security.SecurityException]::new(
            "Security violation: Non-standard port '$($uri.Port)' is not allowed for $providerDisplay repository URLs."
        )
    }

    if (-not [string]::IsNullOrEmpty($uri.Query))
    {
        throw [System.ArgumentException]::new(
            "$providerDisplay repository URL must not include query parameters ('$($uri.AbsolutePath)'). Use https://$apiHost/<group>/<project> or https://$apiHost/<group>/<project>/-/tree/<ref>."
        )
    }

    # 4. Parse raw path segments before Uri dot-segment canonicalization (blocks /-/tree/feat/../secret)
    $rawPath = ($candidate -replace '(?i)^https://[^/?#]+', '') -replace '[?#].*$', ''
    $rawSegments = $rawPath.Split([char[]]@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)
    if ($rawSegments.Length -lt 2)
    {
        throw [System.ArgumentException]::new(
            "Incomplete $providerDisplay repository URL '$($uri.GetLeftPart([System.UriPartial]::Path))'. Expected https://$apiHost/<group>/<project>."
        )
    }

    # Locate GitLab's canonical '/-/' route separator
    $dashIdx = -1
    for ($i = 0; $i -lt $rawSegments.Length; $i++)
    {
        if ($rawSegments[$i] -eq '-')
        {
            $dashIdx = $i
            break
        }
    }

    $projectSegmentsRaw = $null
    $refSegmentsRaw = $null

    if ($dashIdx -ge 0)
    {
        if ($dashIdx -lt 2)
        {
            throw [System.ArgumentException]::new(
                "Incomplete $providerDisplay project path in URL '$rawPath'. Expected https://$apiHost/<group>/<project>/-/tree/<ref>."
            )
        }

        if (($dashIdx + 2) -ge $rawSegments.Length)
        {
            throw [System.ArgumentException]::new(
                "Unsupported $providerDisplay URL path '$rawPath'. Pass the repository root or a branch/tag tree URL (https://$apiHost/<group>/<project>/-/tree/<ref>)."
            )
        }

        $routeType = [System.Uri]::UnescapeDataString($rawSegments[$dashIdx + 1])
        if (-not [string]::Equals($routeType, 'tree', [System.StringComparison]::OrdinalIgnoreCase))
        {
            throw [System.ArgumentException]::new(
                "Unsupported $providerDisplay URL path '$rawPath'. Pass the repository root (https://$apiHost/<group>/<project>) or a branch/tag tree URL (https://$apiHost/<group>/<project>/-/tree/<ref>)."
            )
        }

        $projectSegmentsRaw = @($rawSegments[0..($dashIdx - 1)])
        $refSegmentsRaw = @($rawSegments[($dashIdx + 2)..($rawSegments.Length - 1)])
    }
    elseif ($rawSegments.Length -ge 4 -and [string]::Equals([System.Uri]::UnescapeDataString($rawSegments[2]), 'tree', [System.StringComparison]::OrdinalIgnoreCase))
    {
        # Legacy 2-segment GitLab tree URL (https://<host>/<owner>/<project>/tree/<ref>)
        $projectSegmentsRaw = @($rawSegments[0..1])
        $refSegmentsRaw = @($rawSegments[3..($rawSegments.Length - 1)])
    }
    elseif ($rawSegments.Length -ge 4 -and [string]::Equals([System.Uri]::UnescapeDataString($rawSegments[2]), 'blob', [System.StringComparison]::OrdinalIgnoreCase))
    {
        throw [System.ArgumentException]::new(
            "Unsupported $providerDisplay URL path '$rawPath'. Pass the repository root (https://$apiHost/<group>/<project>) or a branch/tag tree URL (https://$apiHost/<group>/<project>/-/tree/<ref>)."
        )
    }
    else
    {
        $projectSegmentsRaw = @($rawSegments)
    }

    if ($projectSegmentsRaw.Length -gt 20)
    {
        throw [System.ArgumentException]::new(
            "$providerDisplay repository path '$rawPath' exceeds maximum allowed namespace depth."
        )
    }

    $decodedProjectSegments = [System.Collections.Generic.List[string]]::new($projectSegmentsRaw.Length)
    for ($i = 0; $i -lt $projectSegmentsRaw.Length; $i++)
    {
        $seg = [System.Uri]::UnescapeDataString($projectSegmentsRaw[$i])
        if ($i -eq ($projectSegmentsRaw.Length - 1) -and $seg.EndsWith('.git', [System.StringComparison]::OrdinalIgnoreCase) -and $seg.Length -gt 4)
        {
            $seg = $seg.Substring(0, $seg.Length - 4)
        }

        if ([string]::IsNullOrWhiteSpace($seg) -or $seg -eq '.' -or $seg -eq '..' -or
                $seg.IndexOfAny([char[]]@('/', '\', [char]0)) -ge 0 -or
                $seg -notmatch '^[A-Za-z0-9_][A-Za-z0-9._-]{0,254}$')
        {
            throw [System.ArgumentException]::new(
                "Invalid $providerDisplay namespace or project segment '$seg' in repository URL."
            )
        }

        $decodedProjectSegments.Add($seg)
    }

    $gitRef = $null
    if ($null -ne $refSegmentsRaw -and $refSegmentsRaw.Length -gt 0)
    {
        $decodedRefSegments = [System.Collections.Generic.List[string]]::new($refSegmentsRaw.Length)
        foreach ($rawRefSeg in $refSegmentsRaw)
        {
            $seg = [System.Uri]::UnescapeDataString($rawRefSeg)
            if ([string]::IsNullOrWhiteSpace($seg) -or $seg -eq '.' -or $seg -eq '..' -or $seg.IndexOfAny([char[]]@('/', '\', [char]0)) -ge 0)
            {
                throw [System.ArgumentException]::new(
                    "Invalid Git ref segment '$seg' in $providerDisplay URL '$rawPath'."
                )
            }
            $decodedRefSegments.Add($seg)
        }
        $gitRef = $decodedRefSegments -join '/'
    }

    $repository = $decodedProjectSegments -join '/'
    $owner = $decodedProjectSegments[0]
    $repo = $decodedProjectSegments[$decodedProjectSegments.Count - 1]
    $defaultFileStem = $decodedProjectSegments -join '-'

    $normalizedUrl = if ($null -ne $gitRef)
    {
        "https://$apiHost/$repository/-/tree/$gitRef"
    }
    else
    {
        "https://$apiHost/$repository"
    }

    $encodedProjectPath = [System.Uri]::EscapeDataString($repository)
    $apiZipballUrl = if ($null -ne $gitRef)
    {
        "https://$apiHost/api/v4/projects/$encodedProjectPath/repository/archive.zip?sha=$([System.Uri]::EscapeDataString($gitRef))"
    }
    else
    {
        "https://$apiHost/api/v4/projects/$encodedProjectPath/repository/archive.zip"
    }

    return @{
        Provider            = $provider
        ProviderDisplayName = $providerDisplay
        ApiHost             = $apiHost
        EnvVariableNames    = $envVarNames
        TempPrefix          = $tempPrefix
        Owner               = $owner
        Repo                = $repo
        Repository          = $repository
        DefaultFileStem     = $defaultFileStem
        Ref                 = $gitRef
        NormalizedUrl       = $normalizedUrl
        ApiZipballUrl       = $apiZipballUrl
    }
}

function Get-GitLabCliToken
{
    <#
    .SYNOPSIS
    Silently queries GitLab CLI ('glab config get token --host <ApiHost>') for a host-scoped authentication token
    and returns a read-only SecureString. Returns $null cleanly if 'glab' is not installed, unauthenticated, or times out.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ApiHost
    )

    $glabCmd = Get-Command -Name 'glab' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $glabCmd -or [string]::IsNullOrWhiteSpace($glabCmd.Source))
    {
        return $null
    }

    $proc = $null
    $rawToken = $null
    try
    {
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $glabCmd.Source
        $psi.Arguments = "config get token --host $ApiHost"
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardInput = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $utf8NoBom
        $psi.StandardErrorEncoding = $utf8NoBom

        $proc = [System.Diagnostics.Process]::Start($psi)
        try { $proc.StandardInput.Close() } catch { }

        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        if (-not $proc.WaitForExit(5000))
        {
            try { $proc.Kill() } catch { }
            return $null
        }

        if ($proc.ExitCode -ne 0)
        {
            return $null
        }

        $rawToken = $outTask.GetAwaiter().GetResult()
        [void]$errTask.GetAwaiter().GetResult()

        if ([string]::IsNullOrWhiteSpace($rawToken))
        {
            return $null
        }

        return (ConvertTo-ArchiveLensSecureString -Plaintext $rawToken.Trim())
    }
    catch
    {
        return $null
    }
    finally
    {
        $rawToken = $null
        if ($null -ne $proc)
        {
            $proc.Dispose()
        }
    }
}

function Resolve-GitLabAccessToken
{
    <#
    .SYNOPSIS
    Resolves a GitLab or Hamgit authentication token across Tiers 1-3:
      1. -GitToken (SecureString) -> -GitTokenPlaintext (-Token / -GLToken)
      2. Provider environment variables (HAMGIT_TOKEN -> GITLAB_TOKEN -> GL_TOKEN for Hamgit; GITLAB_TOKEN -> GL_TOKEN for GitLab)
      3. GitLab CLI ('glab config get token --host <ApiHost>')
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$RepoInfo,

        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$GitToken = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$GitTokenPlaintext = $null
    )

    $envVars = if ($null -ne $RepoInfo.EnvVariableNames -and $RepoInfo.EnvVariableNames.Count -gt 0)
    {
        [string[]]$RepoInfo.EnvVariableNames
    }
    else
    {
        @('GITLAB_TOKEN', 'GL_TOKEN')
    }

    # 1. Tiers 1 & 2: Parameter and Environment variables
    $handle = Resolve-ArchiveLensSecret `
        -SecureSecret $GitToken `
        -PlaintextSecret $GitTokenPlaintext `
        -EnvironmentVariableNames $envVars `
        -SecretLabel "$($RepoInfo.ProviderDisplayName) token" `
        -SecureParameterName '-GitToken'

    if ($handle.HasSecret)
    {
        return $handle
    }

    # 2. Tier 3: Host-scoped GitLab CLI ('glab')
    $cliSecret = Get-GitLabCliToken -ApiHost $RepoInfo.ApiHost
    if ($null -ne $cliSecret -and $cliSecret.Length -gt 0)
    {
        Write-Verbose "Resolved $($RepoInfo.ProviderDisplayName) authentication token via GitLab CLI (glab) for '$($RepoInfo.ApiHost)'."
        return @{
            Secret              = $cliSecret
            Source              = 'GitLabCli'
            EnvironmentVariable = $null
            OwnsSecret          = $true
            HasSecret           = $true
        }
    }

    return $handle
}

function Test-GitLabDownloadHostAllowed
{
    <#
    .SYNOPSIS
    Validates that an HTTP request or redirect target uses HTTPS on default port 443 without UserInfo
    and remains strictly on the originating GitLab/Hamgit host or a direct subdomain.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Uri]$Uri,

        [Parameter(Mandatory = $true)]
        [string]$ExpectedApiHost
    )

    if (-not [string]::Equals($Uri.Scheme, 'https', [System.StringComparison]::OrdinalIgnoreCase))
    {
        return $false
    }

    if (-not $Uri.IsDefaultPort)
    {
        return $false
    }

    if (-not [string]::IsNullOrEmpty($Uri.UserInfo))
    {
        return $false
    }

    $hostLower = $Uri.Host.ToLowerInvariant()
    $baseHost = $ExpectedApiHost.ToLowerInvariant()

    if ($hostLower -eq $baseHost -or $hostLower -eq "www.$baseHost")
    {
        return $true
    }

    $escapedBase = [regex]::Escape($baseHost)
    if ($hostLower -match "^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.$escapedBase$")
    {
        return $true
    }

    return $false
}

function Test-GitLabLoginRedirectUri
{
    <#
    .SYNOPSIS
    Detects whether a same-host redirect points to a GitLab/Hamgit interactive web login or OAuth page
    rather than an archive download endpoint.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Uri]$Uri
    )

    return ($Uri.AbsolutePath -match '(?i)(?:^|/)(?:users/sign_in|oauth/authorize)(?:/|$)')
}

function New-GitLabDownloadException
{
    <#
    .SYNOPSIS
    Translates GitLab/Hamgit HTTP status codes, rate-limit headers, and network errors into actionable exceptions
    tagged with ArchiveLensHttpStatus and ArchiveLensGitLabReason metadata.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$RepoInfo,

        [Parameter()]
        [int]$StatusCode = 0,

        [Parameter()]
        [string]$AuthSource = 'None',

        [Parameter()]
        [AllowNull()]
        [string]$EnvironmentVariable = $null,

        [Parameter()]
        [AllowNull()]
        [string]$RateLimitRemaining = $null,

        [Parameter()]
        [AllowNull()]
        [string]$RateLimitReset = $null,

        [Parameter()]
        [AllowNull()]
        [string]$RetryAfter = $null,

        [Parameter()]
        [AllowNull()]
        [string]$DetailMessage = $null
    )

    $providerName = $RepoInfo.ProviderDisplayName
    $repoLabel = if ($null -ne $RepoInfo.Ref)
    {
        "'$($RepoInfo.Repository)' (ref '$($RepoInfo.Ref)')"
    }
    else
    {
        "'$($RepoInfo.Repository)'"
    }

    $authLabel = switch ($AuthSource)
    {
        'ParameterSecure'    { '-GitToken' }
        'ParameterPlaintext' { '-GitTokenPlaintext' }
        'Environment'        { if (-not [string]::IsNullOrWhiteSpace($EnvironmentVariable)) { "`$env:$EnvironmentVariable" } else { 'environment variable' } }
        'GitLabCli'          { "GitLab CLI (glab for $($RepoInfo.ApiHost))" }
        'Interactive'        { 'the interactively supplied token' }
        default              { 'unauthenticated request' }
    }

    $envHint = if ($RepoInfo.Provider -eq 'hamgit')
    {
        '$env:HAMGIT_TOKEN, $env:GITLAB_TOKEN, $env:GL_TOKEN'
    }
    else
    {
        '$env:GITLAB_TOKEN, $env:GL_TOKEN'
    }

    $safeDetail = Remove-ArchiveLensSensitiveText -Text $DetailMessage
    $reason = 'HttpError'
    $ex = $null

    switch ($StatusCode)
    {
        401 {
            $reason = 'Unauthorized'
            $msg = "$providerName authentication failed (HTTP 401 Unauthorized) for $repoLabel using $authLabel. Verify that your Personal Access Token is valid, not expired, and has 'read_api' or 'read_repository' scope."
            $ex = [System.UnauthorizedAccessException]::new($msg)
        }
        403 {
            if ($RateLimitRemaining -eq '0')
            {
                $reason = 'RateLimited'
                $resetDisplay = ''
                [long]$resetEpoch = 0L
                if (-not [string]::IsNullOrWhiteSpace($RateLimitReset) -and [long]::TryParse($RateLimitReset, [ref]$resetEpoch))
                {
                    $resetUtc = [DateTimeOffset]::FromUnixTimeSeconds($resetEpoch).UtcDateTime
                    $resetDisplay = " Rate limit resets at $($resetUtc.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture))."
                }

                $msg = "$providerName API rate limit exceeded (HTTP 403 Forbidden) while accessing $repoLabel.$resetDisplay"
                $ex = [System.InvalidOperationException]::new($msg)
            }
            elseif (-not [string]::IsNullOrWhiteSpace($RetryAfter))
            {
                $reason = 'RateLimited'
                $msg = "$providerName API rate limit triggered (HTTP 403 Forbidden) for $repoLabel. Retry after $RetryAfter seconds."
                $ex = [System.InvalidOperationException]::new($msg)
            }
            else
            {
                $reason = 'Forbidden'
                $msg = "$providerName denied access (HTTP 403 Forbidden) to $repoLabel using $authLabel. Ensure your token has 'read_api' or 'read_repository' scope and project membership."
                $ex = [System.UnauthorizedAccessException]::new($msg)
            }
        }
        404 {
            $reason = 'NotFound'
            if ($AuthSource -eq 'None')
            {
                $msg = "$providerName repository $repoLabel was not found (HTTP 404). If this is a private repository, authenticate via -GitToken, -GitTokenPlaintext (-Token), $envHint, or GitLab CLI (glab auth login --hostname $($RepoInfo.ApiHost))."
            }
            else
            {
                $msg = "$providerName repository $repoLabel was not found or is not accessible with $authLabel (HTTP 404). Verify the project path, branch/tag name, and token scopes ('read_api' or 'read_repository')."
            }
            $ex = [System.IO.FileNotFoundException]::new($msg)
        }
        429 {
            $reason = 'RateLimited'
            $retryHint = if (-not [string]::IsNullOrWhiteSpace($RetryAfter)) { " Retry after $RetryAfter seconds." } else { '' }
            $msg = "$providerName API rate limit exceeded (HTTP 429 Too Many Requests) for $repoLabel.$retryHint"
            $ex = [System.InvalidOperationException]::new($msg)
        }
        0 {
            $reason = 'NetworkError'
            $msg = "Failed to download $providerName repository $repoLabel due to a network error or timeout. Verify your internet connection, DNS, proxy, and TLS settings. Details: $safeDetail"
            $ex = [System.IO.IOException]::new($msg)
        }
        default {
            $reason = 'HttpError'
            $suffix = if (-not [string]::IsNullOrWhiteSpace($safeDetail)) { " Details: $safeDetail" } else { '' }
            $msg = "$providerName API request failed for $repoLabel with HTTP status $StatusCode.$suffix"
            $ex = [System.IO.IOException]::new($msg)
        }
    }

    $ex.Data['ArchiveLensHttpStatus'] = $StatusCode
    $ex.Data['ArchiveLensGitLabReason'] = $reason
    return $ex
}

function Invoke-GitLabZipballHttpDownload
{
    <#
    .SYNOPSIS
    Downloads a GitLab or Hamgit repository archive.zip to DestinationPath over TLS 1.2 with controlled redirect handling
    (preventing Authorization header leakage off the originating API host) and a streaming byte cap.
    Isolated as a single private function for offline Pester mocking.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$RepoInfo,

        [Parameter(Mandatory = $true)]
        [string]$DestinationPath,

        [Parameter(Mandatory = $true)]
        [long]$MaxDownloadBytes,

        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$Token = $null,

        [Parameter()]
        [string]$AuthSource = 'None',

        [Parameter()]
        [AllowNull()]
        [string]$EnvironmentVariable = $null
    )

    # 1. Ensure TLS 1.2 is enabled additively for Windows PowerShell 5.1 compatibility
    try
    {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    }
    catch
    {
        # Ignore on runtimes where TLS policy is strictly OS-managed
    }

    $expectedApiHost = [string]$RepoInfo.ApiHost
    $currentUri = [System.Uri]::new($RepoInfo.ApiZipballUrl)
    $maxRedirects = 5

    for ($hop = 0; $hop -le $maxRedirects; $hop++)
    {
        if (-not (Test-GitLabDownloadHostAllowed -Uri $currentUri -ExpectedApiHost $expectedApiHost))
        {
            throw [System.Security.SecurityException]::new(
                "Security violation: Refusing to follow redirect to untrusted or non-HTTPS host '$($currentUri.Host)'."
            )
        }

        [System.Net.HttpWebRequest]$request = [System.Net.HttpWebRequest]::Create($currentUri)
        $request.Method = 'GET'
        $request.AllowAutoRedirect = $false
        $request.UserAgent = "ArchiveLens/$Version"
        $request.Accept = 'application/zip, application/octet-stream, */*'
        $request.Timeout = 30000
        $request.ReadWriteTimeout = 60000

        $isPrimaryApiHost = [string]::Equals($currentUri.Host, $expectedApiHost, [System.StringComparison]::OrdinalIgnoreCase)
        if ($isPrimaryApiHost -and $null -ne $Token -and $Token.Length -gt 0)
        {
            Invoke-WithUnprotectedSecret -Secret $Token -Action {
                param([string]$plainToken)
                if (-not [string]::IsNullOrEmpty($plainToken))
                {
                    $request.Headers['Authorization'] = "Bearer $plainToken"
                }
            }
        }

        [System.Net.HttpWebResponse]$response = $null
        [System.Uri]$redirectUri = $null
        try
        {
            $response = [System.Net.HttpWebResponse]$request.GetResponse()
            $statusCode = [int]$response.StatusCode

            # 2. Follow validated redirects without leaking Authorization headers off the originating API host
            if ($statusCode -in @(301, 302, 303, 307, 308))
            {
                $locationHeader = $response.Headers['Location']
                if ([string]::IsNullOrWhiteSpace($locationHeader))
                {
                    throw (New-GitLabDownloadException -RepoInfo $RepoInfo -StatusCode $statusCode -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage 'Redirect response omitted Location header.')
                }

                $nextUri = [System.Uri]::new($currentUri, $locationHeader)
                if (-not (Test-GitLabDownloadHostAllowed -Uri $nextUri -ExpectedApiHost $expectedApiHost))
                {
                    throw [System.Security.SecurityException]::new(
                        "Security violation: $($RepoInfo.ProviderDisplayName) redirect targeted disallowed host '$($nextUri.Host)'."
                    )
                }

                if (Test-GitLabLoginRedirectUri -Uri $nextUri)
                {
                    throw (New-GitLabDownloadException -RepoInfo $RepoInfo -StatusCode 401 -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage "Server redirected archive request to login page '$($nextUri.AbsolutePath)'.")
                }

                $nextIsPrimary = [string]::Equals($nextUri.Host, $expectedApiHost, [System.StringComparison]::OrdinalIgnoreCase)
                $authNote = if ($nextIsPrimary) { "target remains $expectedApiHost" } else { 'Authorization header withheld' }
                Write-Verbose "Following $($RepoInfo.ProviderDisplayName) archive redirect to host '$($nextUri.Host)' ($authNote)."
                $redirectUri = $nextUri
            }
            elseif ($statusCode -ne 200)
            {
                throw (New-GitLabDownloadException -RepoInfo $RepoInfo -StatusCode $statusCode -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable)
            }
            else
            {
                $contentType = [string]$response.ContentType
                if (-not [string]::IsNullOrWhiteSpace($contentType) -and $contentType -match '(?i)^\s*(?:text/html|application/xhtml\+xml)\b')
                {
                    throw (New-GitLabDownloadException -RepoInfo $RepoInfo -StatusCode 401 -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage "Server returned HTML ('$contentType') instead of a ZIP archive; authentication is required.")
                }

                # 3. Enforce Content-Length pre-check and streaming download byte cap
                if ($response.ContentLength -gt 0L -and $response.ContentLength -gt $MaxDownloadBytes)
                {
                    $limitMB = [Math]::Round($MaxDownloadBytes / 1MB, 2)
                    $actualMB = [Math]::Round($response.ContentLength / 1MB, 2)
                    throw [System.InvalidOperationException]::new(
                        "$($RepoInfo.ProviderDisplayName) repository archive size ($actualMB MB) exceeds the configured safety limit of $limitMB MB (-MaxTotalSizeMB)."
                    )
                }

                $respStream = $null
                $fileStream = $null
                [long]$totalDownloaded = 0L
                try
                {
                    $respStream = $response.GetResponseStream()
                    $fileStream = [System.IO.File]::Open($DestinationPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                    $buffer = New-Object byte[] 65536

                    while (($bytesRead = $respStream.Read($buffer, 0, $buffer.Length)) -gt 0)
                    {
                        $totalDownloaded += $bytesRead
                        if ($totalDownloaded -gt $MaxDownloadBytes)
                        {
                            $limitMB = [Math]::Round($MaxDownloadBytes / 1MB, 2)
                            throw [System.InvalidOperationException]::new(
                                "$($RepoInfo.ProviderDisplayName) repository download exceeded the configured safety limit of $limitMB MB (-MaxTotalSizeMB). Download aborted."
                            )
                        }
                        $fileStream.Write($buffer, 0, $bytesRead)
                    }
                }
                catch
                {
                    if ($null -ne $fileStream)
                    {
                        $fileStream.Dispose()
                        $fileStream = $null
                    }
                    if (Test-Path -LiteralPath $DestinationPath -PathType Leaf)
                    {
                        Remove-Item -LiteralPath $DestinationPath -Force -ErrorAction SilentlyContinue
                    }
                    throw
                }
                finally
                {
                    if ($null -ne $fileStream) { $fileStream.Dispose() }
                    if ($null -ne $respStream) { $respStream.Dispose() }
                }

                if ($totalDownloaded -le 0L)
                {
                    if (Test-Path -LiteralPath $DestinationPath -PathType Leaf)
                    {
                        Remove-Item -LiteralPath $DestinationPath -Force -ErrorAction SilentlyContinue
                    }
                    throw [System.IO.InvalidDataException]::new(
                        "$($RepoInfo.ProviderDisplayName) returned an empty archive payload for repository '$($RepoInfo.Repository)'."
                    )
                }

                return @{
                    FilePath        = $DestinationPath
                    BytesDownloaded = $totalDownloaded
                }
            }
        }
        catch [System.Net.WebException]
        {
            $webEx = $_.Exception
            $errResp = $webEx.Response -as [System.Net.HttpWebResponse]
            if ($null -ne $errResp)
            {
                try
                {
                    $errStatus = [int]$errResp.StatusCode

                    # Handle HTTP 308 (and any throwing 3xx) on Windows PowerShell 5.1 / .NET Framework
                    if ($errStatus -in @(301, 302, 303, 307, 308))
                    {
                        $locationHeader = $errResp.Headers['Location']
                        if ([string]::IsNullOrWhiteSpace($locationHeader))
                        {
                            throw (New-GitLabDownloadException -RepoInfo $RepoInfo -StatusCode $errStatus -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage 'Redirect response omitted Location header.')
                        }

                        $nextUri = [System.Uri]::new($currentUri, $locationHeader)
                        if (-not (Test-GitLabDownloadHostAllowed -Uri $nextUri -ExpectedApiHost $expectedApiHost))
                        {
                            throw [System.Security.SecurityException]::new(
                                "Security violation: $($RepoInfo.ProviderDisplayName) redirect targeted disallowed host '$($nextUri.Host)'."
                            )
                        }

                        if (Test-GitLabLoginRedirectUri -Uri $nextUri)
                        {
                            throw (New-GitLabDownloadException -RepoInfo $RepoInfo -StatusCode 401 -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage "Server redirected archive request to login page '$($nextUri.AbsolutePath)'.")
                        }

                        $nextIsPrimary = [string]::Equals($nextUri.Host, $expectedApiHost, [System.StringComparison]::OrdinalIgnoreCase)
                        $authNote = if ($nextIsPrimary) { "target remains $expectedApiHost" } else { 'Authorization header withheld' }
                        Write-Verbose "Following $($RepoInfo.ProviderDisplayName) archive redirect (HTTP $errStatus) to host '$($nextUri.Host)' ($authNote)."
                        $redirectUri = $nextUri
                    }
                    else
                    {
                        $rlRemaining = $errResp.Headers['RateLimit-Remaining']
                        $rlReset = $errResp.Headers['RateLimit-Reset']
                        $retryAfter = $errResp.Headers['Retry-After']
                        $bodySnippet = $null

                        try
                        {
                            $errStream = $errResp.GetResponseStream()
                            if ($null -ne $errStream)
                            {
                                $reader = [System.IO.StreamReader]::new($errStream, [System.Text.Encoding]::UTF8)
                                try
                                {
                                    $buf = New-Object char[] 1024
                                    $readLen = $reader.Read($buf, 0, $buf.Length)
                                    if ($readLen -gt 0)
                                    {
                                        $bodySnippet = [string]::new($buf, 0, $readLen)
                                    }
                                }
                                finally
                                {
                                    $reader.Dispose()
                                }
                            }
                        }
                        catch
                        {
                            # Ignore unreadable error body
                        }

                        throw (New-GitLabDownloadException `
                            -RepoInfo $RepoInfo `
                            -StatusCode $errStatus `
                            -AuthSource $AuthSource `
                            -EnvironmentVariable $EnvironmentVariable `
                            -RateLimitRemaining $rlRemaining `
                            -RateLimitReset $rlReset `
                            -RetryAfter $retryAfter `
                            -DetailMessage $bodySnippet)
                    }
                }
                finally
                {
                    $errResp.Dispose()
                }
            }
            else
            {
                $netDetail = if ($webEx.Status -eq [System.Net.WebExceptionStatus]::Timeout)
                {
                    'The connection or download timed out.'
                }
                else
                {
                    $webEx.Message
                }

                throw (New-GitLabDownloadException `
                    -RepoInfo $RepoInfo `
                    -StatusCode 0 `
                    -AuthSource $AuthSource `
                    -EnvironmentVariable $EnvironmentVariable `
                    -DetailMessage $netDetail)
            }
        }
        finally
        {
            if ($null -ne $response)
            {
                $response.Dispose()
            }
        }

        if ($null -ne $redirectUri)
        {
            $currentUri = $redirectUri
            continue
        }
    }

    throw [System.IO.IOException]::new(
        "$($RepoInfo.ProviderDisplayName) archive download for '$($RepoInfo.Repository)' exceeded maximum redirect limit ($maxRedirects)."
    )
}

function Get-GitLabRepositoryZipball
{
    <#
    .SYNOPSIS
    Orchestrates the 4-tier GitLab/Hamgit authentication cascade and downloads the repository zipball to DestinationPath:
      Tier 1: -GitToken / -GitTokenPlaintext (-Token / -GLToken)
      Tier 2: HAMGIT_TOKEN (for Hamgit) -> GITLAB_TOKEN -> GL_TOKEN
      Tier 3: GitLab CLI ('glab config get token --host <ApiHost>')
      Tier 4: Interactive masked Read-Host -AsSecureString prompt (single retry on HTTP 401/404)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$RepoInfo,

        [Parameter(Mandatory = $true)]
        [string]$DestinationPath,

        [Parameter(Mandatory = $true)]
        [long]$MaxDownloadBytes,

        [Parameter(Mandatory = $true)]
        [string]$Version,

        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$GitToken = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$GitTokenPlaintext = $null,

        [Parameter()]
        [bool]$NoInteractive = $false,

        [Parameter()]
        [bool]$IsStdoutMode = $false
    )

    $tokenHandle = $null
    try
    {
        # 1. Resolve Tiers 1-3 token
        $tokenHandle = Resolve-GitLabAccessToken `
            -RepoInfo $RepoInfo `
            -GitToken $GitToken `
            -GitTokenPlaintext $GitTokenPlaintext

        try
        {
            return (Invoke-GitLabZipballHttpDownload `
                -RepoInfo $RepoInfo `
                -DestinationPath $DestinationPath `
                -MaxDownloadBytes $MaxDownloadBytes `
                -Version $Version `
                -Token $tokenHandle.Secret `
                -AuthSource $tokenHandle.Source `
                -EnvironmentVariable $tokenHandle.EnvironmentVariable)
        }
        catch
        {
            $httpStatus = if ($null -ne $_.Exception.Data -and $_.Exception.Data.Contains('ArchiveLensHttpStatus'))
            {
                [int]$_.Exception.Data['ArchiveLensHttpStatus']
            }
            else
            {
                0
            }

            if ($httpStatus -notin @(401, 404))
            {
                throw
            }

            # 2. Explicit token parameter fails fast (matches GitHub and -Password behavior for CI reliability)
            if ($tokenHandle.Source -in @('ParameterSecure', 'ParameterPlaintext'))
            {
                throw
            }

            # 3. Tier 4: Interactive fallback prompt (single retry) when session is interactive
            if (-not (Test-ArchiveLensInteractiveAllowed -NoInteractive $NoInteractive -IsStdoutMode $IsStdoutMode))
            {
                throw
            }

            if ($tokenHandle.HasSecret)
            {
                $ambientLabel = if ($tokenHandle.Source -eq 'GitLabCli')
                {
                    "GitLab CLI token for $($RepoInfo.ApiHost)"
                }
                elseif (-not [string]::IsNullOrWhiteSpace($tokenHandle.EnvironmentVariable))
                {
                    "`$env:$($tokenHandle.EnvironmentVariable)"
                }
                else
                {
                    "ambient $($RepoInfo.ProviderDisplayName) token"
                }
                $noticeMsg = "$($RepoInfo.ProviderDisplayName) returned HTTP $httpStatus for '$($RepoInfo.Repository)' using $ambientLabel. Enter a $($RepoInfo.ProviderDisplayName) Personal Access Token to retry."
                if ($IsStdoutMode) { [Console]::Error.WriteLine($noticeMsg) } else { Write-Host $noticeMsg -ForegroundColor Yellow }
            }

            $promptToken = $null
            try
            {
                $promptToken = Read-ArchiveLensSecretInteractive -Prompt "Enter $($RepoInfo.ProviderDisplayName) Personal Access Token for '$($RepoInfo.Repository)'"
                if ($null -eq $promptToken -or $promptToken.Length -eq 0)
                {
                    throw [System.UnauthorizedAccessException]::new(
                        "No $($RepoInfo.ProviderDisplayName) Personal Access Token was provided for '$($RepoInfo.Repository)'. Operation cancelled."
                    )
                }

                return (Invoke-GitLabZipballHttpDownload `
                    -RepoInfo $RepoInfo `
                    -DestinationPath $DestinationPath `
                    -MaxDownloadBytes $MaxDownloadBytes `
                    -Version $Version `
                    -Token $promptToken `
                    -AuthSource 'Interactive')
            }
            finally
            {
                if ($null -ne $promptToken)
                {
                    try { $promptToken.Dispose() } catch { }
                    $promptToken = $null
                }
            }
        }
    }
    finally
    {
        Clear-ArchiveLensSecretHandle -SecretHandle $tokenHandle
    }
}