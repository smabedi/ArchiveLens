function Test-GitHubRepositoryUrl
{
    <#
    .SYNOPSIS
    Determines whether an -ArchivePath value is a remote URL or scheme-less GitHub repository shorthand
    rather than a local filesystem path.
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

    # Route explicit URL schemes (https://, http://, file://, git://, ssh://, etc.) through strict GitHub URL validation
    if ($trimmed -match '^[A-Za-z][A-Za-z0-9+.-]*://')
    {
        return $true
    }

    # Route scheme-less github.com shorthand (including embedded-credential attempts) unless a literal local file or folder exists
    if ($trimmed -match '^(?i)(?:[^\\/\s]+@)?(?:www\.)?github\.com/')
    {
        if (Test-Path -LiteralPath $trimmed)
        {
            return $false
        }
        return $true
    }

    return $false
}

function ConvertFrom-GitHubRepositoryUrl
{
    <#
    .SYNOPSIS
    Strictly validates and normalizes a GitHub repository URL into owner, repo, optional git ref,
    normalized display URL, and GitHub REST API zipball URL. Enforces HTTPS-only, host allowlisting,
    no embedded credentials, and safe path/ref segments.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RepositoryUrl
    )

    $trimmed = $RepositoryUrl.Trim().Trim('"').Trim("'")
    if ([string]::IsNullOrWhiteSpace($trimmed))
    {
        throw [System.ArgumentException]::new('GitHub repository URL cannot be empty or whitespace.')
    }

    # 1. Reject scheme-less embedded credentials before normalization without echoing the secret
    if ($trimmed -match '^(?i)[^\\/\s]+@(?:www\.)?github\.com/')
    {
        throw [System.Security.SecurityException]::new(
            'Security violation: Embedded credentials in GitHub URLs (user:pass@github.com) are not allowed. Use -GitHubToken, GITHUB_TOKEN, GH_TOKEN, or GitHub CLI (gh auth login) instead.'
        )
    }

    # 2. Prepend https:// for scheme-less github.com/owner/repo shorthand
    $candidate = $trimmed
    if ($candidate -match '^(?i)(?:www\.)?github\.com/')
    {
        $candidate = "https://$candidate"
    }

    [System.Uri]$uri = $null
    if (-not [System.Uri]::TryCreate($candidate, [System.UriKind]::Absolute, [ref]$uri))
    {
        $safeInput = Remove-ArchiveLensSensitiveText -Text $trimmed
        throw [System.ArgumentException]::new(
            "Invalid GitHub repository URL '$safeInput'. Expected format: https://github.com/<owner>/<repo> or https://github.com/<owner>/<repo>/tree/<ref>."
        )
    }

    # 3. Enforce HTTPS-only, no embedded UserInfo, default port 443, and strict github.com host
    if (-not [string]::IsNullOrEmpty($uri.UserInfo))
    {
        throw [System.Security.SecurityException]::new(
            'Security violation: Embedded credentials in GitHub URLs (user:pass@github.com) are not allowed. Use -GitHubToken, GITHUB_TOKEN, GH_TOKEN, or GitHub CLI (gh auth login) instead.'
        )
    }

    if (-not [string]::Equals($uri.Scheme, 'https', [System.StringComparison]::OrdinalIgnoreCase))
    {
        throw [System.Security.SecurityException]::new(
            "Security violation: Only HTTPS GitHub repository URLs are supported (received scheme '$($uri.Scheme)'). Use https://github.com/<owner>/<repo>."
        )
    }

    $hostLower = $uri.Host.ToLowerInvariant()
    if ($hostLower -ne 'github.com' -and $hostLower -ne 'www.github.com')
    {
        throw [System.Security.SecurityException]::new(
            "Security violation: Remote URLs are restricted strictly to github.com, gitlab.com, and hamgit.ir (received host '$($uri.Host)'). ArchiveLens will not connect or send credentials to untrusted hosts."
        )
    }

    if (-not $uri.IsDefaultPort)
    {
        throw [System.Security.SecurityException]::new(
            "Security violation: Non-standard port '$($uri.Port)' is not allowed for GitHub repository URLs."
        )
    }

    if (-not [string]::IsNullOrEmpty($uri.Query))
    {
        throw [System.ArgumentException]::new(
            "GitHub repository URL must not include query parameters ('$($uri.AbsolutePath)'). Use https://github.com/<owner>/<repo> or https://github.com/<owner>/<repo>/tree/<ref>."
        )
    }

    # 4. Parse and validate raw path segments before Uri dot-segment canonicalization (blocks /tree/feat/../secret)
    $rawPath = ($candidate -replace '(?i)^https://[^/?#]+', '') -replace '[?#].*$', ''
    $rawSegments = $rawPath.Split([char[]]@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)
    if ($rawSegments.Length -lt 2)
    {
        throw [System.ArgumentException]::new(
            "Incomplete GitHub repository URL '$($uri.GetLeftPart([System.UriPartial]::Path))'. Expected https://github.com/<owner>/<repo>."
        )
    }

    $owner = [System.Uri]::UnescapeDataString($rawSegments[0])
    $repo = [System.Uri]::UnescapeDataString($rawSegments[1])

    if ($repo.EndsWith('.git', [System.StringComparison]::OrdinalIgnoreCase) -and $repo.Length -gt 4)
    {
        $repo = $repo.Substring(0, $repo.Length - 4)
    }

    if ($owner -notmatch '^[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?$')
    {
        throw [System.ArgumentException]::new(
            "Invalid GitHub owner segment '$owner' in repository URL."
        )
    }

    if ($repo -eq '.' -or $repo -eq '..' -or $repo -notmatch '^[A-Za-z0-9._-]{1,100}$')
    {
        throw [System.ArgumentException]::new(
            "Invalid GitHub repository name '$repo' in repository URL."
        )
    }

    $gitRef = $null
    $encodedRef = $null

    if ($rawSegments.Length -gt 2)
    {
        $subPathType = [System.Uri]::UnescapeDataString($rawSegments[2])
        if (-not [string]::Equals($subPathType, 'tree', [System.StringComparison]::OrdinalIgnoreCase) -or $rawSegments.Length -lt 4)
        {
            throw [System.ArgumentException]::new(
                "Unsupported GitHub URL path '$rawPath'. Pass the repository root (https://github.com/$owner/$repo) or a branch/tag tree URL (https://github.com/$owner/$repo/tree/<ref>)."
            )
        }

        $decodedRefSegments = [System.Collections.Generic.List[string]]::new()
        $encodedRefSegments = [System.Collections.Generic.List[string]]::new()

        for ($i = 3; $i -lt $rawSegments.Length; $i++)
        {
            $seg = [System.Uri]::UnescapeDataString($rawSegments[$i])
            if ([string]::IsNullOrWhiteSpace($seg) -or $seg -eq '.' -or $seg -eq '..' -or $seg.IndexOfAny([char[]]@('/', '\', [char]0)) -ge 0)
            {
                throw [System.ArgumentException]::new(
                    "Invalid Git ref segment '$seg' in GitHub URL '$rawPath'."
                )
            }
            $decodedRefSegments.Add($seg)
            $encodedRefSegments.Add([System.Uri]::EscapeDataString($seg))
        }

        $gitRef = $decodedRefSegments -join '/'
        $encodedRef = $encodedRefSegments -join '/'
    }

    $repository = "$owner/$repo"
    $normalizedUrl = if ($null -ne $gitRef)
    {
        "https://github.com/$owner/$repo/tree/$gitRef"
    }
    else
    {
        "https://github.com/$owner/$repo"
    }

    $encodedOwner = [System.Uri]::EscapeDataString($owner)
    $encodedRepo = [System.Uri]::EscapeDataString($repo)
    $apiZipballUrl = if ($null -ne $encodedRef)
    {
        "https://api.github.com/repos/$encodedOwner/$encodedRepo/zipball/$encodedRef"
    }
    else
    {
        "https://api.github.com/repos/$encodedOwner/$encodedRepo/zipball"
    }

    return @{
        Provider            = 'github'
        ProviderDisplayName = 'GitHub'
        ApiHost             = 'api.github.com'
        TempPrefix          = 'ArchiveLens_GitHub_'
        Owner               = $owner
        Repo                = $repo
        Repository          = $repository
        DefaultFileStem     = "$owner-$repo"
        Ref                 = $gitRef
        NormalizedUrl       = $normalizedUrl
        ApiZipballUrl       = $apiZipballUrl
    }
}

function Get-GitHubCliToken
{
    <#
    .SYNOPSIS
    Silently queries GitHub CLI ('gh auth token') for an authenticated token and returns a read-only SecureString.
    Returns $null cleanly if 'gh' is not installed, unauthenticated, or times out.
    #>
    [CmdletBinding()]
    param()

    $ghCmd = Get-Command -Name 'gh' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -eq $ghCmd -or [string]::IsNullOrWhiteSpace($ghCmd.Source))
    {
        return $null
    }

    $proc = $null
    $rawToken = $null
    try
    {
        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $psi = [System.Diagnostics.ProcessStartInfo]::new()
        $psi.FileName = $ghCmd.Source
        $psi.Arguments = 'auth token'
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

function Resolve-GitHubAccessToken
{
    <#
    .SYNOPSIS
    Resolves a GitHub authentication token across Tiers 1-3:
      1. -GitHubToken (SecureString) -> -GitHubTokenPlaintext (-GHToken)
      2. $env:GITHUB_TOKEN -> $env:GH_TOKEN
      3. GitHub CLI ('gh auth token')
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$GitHubToken = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$GitHubTokenPlaintext = $null
    )

    # 1. Tiers 1 & 2: Parameter and Environment variables
    $handle = Resolve-ArchiveLensSecret `
        -SecureSecret $GitHubToken `
        -PlaintextSecret $GitHubTokenPlaintext `
        -EnvironmentVariableNames @('GITHUB_TOKEN', 'GH_TOKEN') `
        -SecretLabel 'GitHub token' `
        -SecureParameterName '-GitHubToken'

    if ($handle.HasSecret)
    {
        return $handle
    }

    # 2. Tier 3: GitHub CLI ('gh auth token')
    $cliSecret = Get-GitHubCliToken
    if ($null -ne $cliSecret -and $cliSecret.Length -gt 0)
    {
        Write-Verbose 'Resolved GitHub authentication token via GitHub CLI (gh auth token).'
        return @{
            Secret              = $cliSecret
            Source              = 'GitHubCli'
            EnvironmentVariable = $null
            OwnsSecret          = $true
            HasSecret           = $true
        }
    }

    return $handle
}

function Test-GitHubDownloadHostAllowed
{
    <#
    .SYNOPSIS
    Validates that an HTTP request or redirect target uses HTTPS on default port 443 without UserInfo
    and targets an official GitHub API or archive download host.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Uri]$Uri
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
    if ($hostLower -in @('api.github.com', 'codeload.github.com', 'github.com', 'objects.githubusercontent.com'))
    {
        return $true
    }

    if ($hostLower -match '^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.githubusercontent\.com$')
    {
        return $true
    }

    return $false
}

function New-GitHubDownloadException
{
    <#
    .SYNOPSIS
    Translates GitHub HTTP status codes, rate-limit headers, and network errors into actionable exceptions
    tagged with ArchiveLensHttpStatus and ArchiveLensGitHubReason metadata.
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
        'ParameterSecure'    { '-GitToken (-GitHubToken)' }
        'ParameterPlaintext' { '-GitTokenPlaintext (-GitHubTokenPlaintext)' }
        'Environment'        { if (-not [string]::IsNullOrWhiteSpace($EnvironmentVariable)) { "`$env:$EnvironmentVariable" } else { 'environment variable' } }
        'GitHubCli'          { 'GitHub CLI (gh auth token)' }
        'Interactive'        { 'the interactively supplied token' }
        default              { 'unauthenticated request' }
    }

    $safeDetail = Remove-ArchiveLensSensitiveText -Text $DetailMessage
    $reason = 'HttpError'
    $ex = $null

    switch ($StatusCode)
    {
        401 {
            $reason = 'Unauthorized'
            $msg = "GitHub authentication failed (HTTP 401 Unauthorized) for $repoLabel using $authLabel. Verify that your token is valid, not expired, and has repository read access."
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

                $authHint = if ($AuthSource -eq 'None')
                {
                    ' Authenticate with GitHub CLI (gh auth login), $env:GITHUB_TOKEN, or -GitToken (-GitHubToken) to raise your hourly limit from 60 to 5,000 requests.'
                }
                else
                {
                    ''
                }

                $msg = "GitHub API rate limit exceeded (HTTP 403 Forbidden) while accessing $repoLabel.$resetDisplay$authHint"
                $ex = [System.InvalidOperationException]::new($msg)
            }
            elseif (-not [string]::IsNullOrWhiteSpace($RetryAfter))
            {
                $reason = 'RateLimited'
                $msg = "GitHub API secondary rate limit triggered (HTTP 403 Forbidden) for $repoLabel. Retry after $RetryAfter seconds."
                $ex = [System.InvalidOperationException]::new($msg)
            }
            else
            {
                $reason = 'Forbidden'
                $msg = "GitHub denied access (HTTP 403 Forbidden) to $repoLabel using $authLabel. Ensure your token has 'repo' scope (classic PAT) or 'Contents: Read-only' permission (fine-grained PAT), and SSO authorization if required by the organization."
                $ex = [System.UnauthorizedAccessException]::new($msg)
            }
        }
        404 {
            $reason = 'NotFound'
            if ($AuthSource -eq 'None')
            {
                $msg = "GitHub repository $repoLabel was not found (HTTP 404). If this is a private repository, authenticate via -GitToken (-GitHubToken), -GitTokenPlaintext (-Token / -GHToken), `$env:GITHUB_TOKEN, `$env:GH_TOKEN, or GitHub CLI (gh auth login)."
            }
            else
            {
                $msg = "GitHub repository $repoLabel was not found or is not accessible with $authLabel (HTTP 404). Verify the repository URL, branch/tag name, and token repository permissions."
            }
            $ex = [System.IO.FileNotFoundException]::new($msg)
        }
        0 {
            $reason = 'NetworkError'
            $msg = "Failed to download GitHub repository $repoLabel due to a network error or timeout. Verify your internet connection, DNS, proxy, and TLS settings. Details: $safeDetail"
            $ex = [System.IO.IOException]::new($msg)
        }
        default {
            $reason = 'HttpError'
            $suffix = if (-not [string]::IsNullOrWhiteSpace($safeDetail)) { " Details: $safeDetail" } else { '' }
            $msg = "GitHub API request failed for $repoLabel with HTTP status $StatusCode.$suffix"
            $ex = [System.IO.IOException]::new($msg)
        }
    }

    $ex.Data['ArchiveLensHttpStatus'] = $StatusCode
    $ex.Data['ArchiveLensGitHubReason'] = $reason
    return $ex
}

function Invoke-GitHubZipballHttpDownload
{
    <#
    .SYNOPSIS
    Downloads a GitHub repository zipball to DestinationPath over TLS 1.2 with controlled redirect handling
    (preventing Authorization header leakage to codeload.github.com or untrusted hosts) and a streaming byte cap.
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

    $currentUri = [System.Uri]::new($RepoInfo.ApiZipballUrl)
    $maxRedirects = 5

    for ($hop = 0; $hop -le $maxRedirects; $hop++)
    {
        if (-not (Test-GitHubDownloadHostAllowed -Uri $currentUri))
        {
            throw [System.Security.SecurityException]::new(
                "Security violation: Refusing to follow redirect to untrusted or non-HTTPS host '$($currentUri.Host)'."
            )
        }

        [System.Net.HttpWebRequest]$request = [System.Net.HttpWebRequest]::Create($currentUri)
        $request.Method = 'GET'
        $request.AllowAutoRedirect = $false
        $request.UserAgent = "ArchiveLens/$Version"
        $request.Timeout = 30000
        $request.ReadWriteTimeout = 60000

        $isGitHubApiHost = [string]::Equals($currentUri.Host, 'api.github.com', [System.StringComparison]::OrdinalIgnoreCase)
        if ($isGitHubApiHost)
        {
            $request.Accept = 'application/vnd.github+json'
            $request.Headers.Add('X-GitHub-Api-Version', '2022-11-28')

            if ($null -ne $Token -and $Token.Length -gt 0)
            {
                Invoke-WithUnprotectedSecret -Secret $Token -Action {
                    param([string]$plainToken)
                    if (-not [string]::IsNullOrEmpty($plainToken))
                    {
                        $request.Headers['Authorization'] = "Bearer $plainToken"
                    }
                }
            }
        }

        [System.Net.HttpWebResponse]$response = $null
        [System.Uri]$redirectUri = $null
        try
        {
            $response = [System.Net.HttpWebResponse]$request.GetResponse()
            $statusCode = [int]$response.StatusCode

            # 2. Follow validated GitHub redirects without leaking Authorization headers off api.github.com
            if ($statusCode -in @(301, 302, 303, 307, 308))
            {
                $locationHeader = $response.Headers['Location']
                if ([string]::IsNullOrWhiteSpace($locationHeader))
                {
                    throw (New-GitHubDownloadException -RepoInfo $RepoInfo -StatusCode $statusCode -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage 'Redirect response omitted Location header.')
                }

                $nextUri = [System.Uri]::new($currentUri, $locationHeader)
                if (-not (Test-GitHubDownloadHostAllowed -Uri $nextUri))
                {
                    throw [System.Security.SecurityException]::new(
                        "Security violation: GitHub redirect targeted disallowed host '$($nextUri.Host)'."
                    )
                }

                $nextIsApiHost = [string]::Equals($nextUri.Host, 'api.github.com', [System.StringComparison]::OrdinalIgnoreCase)
                $authNote = if ($nextIsApiHost) { 'target remains api.github.com' } else { 'Authorization header withheld' }
                Write-Verbose "Following GitHub zipball redirect to host '$($nextUri.Host)' ($authNote)."
                $redirectUri = $nextUri
            }
            elseif ($statusCode -ne 200)
            {
                throw (New-GitHubDownloadException -RepoInfo $RepoInfo -StatusCode $statusCode -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable)
            }
            else
            {
                # 3. Enforce Content-Length pre-check and streaming download byte cap
                if ($response.ContentLength -gt 0L -and $response.ContentLength -gt $MaxDownloadBytes)
                {
                    $limitMB = [Math]::Round($MaxDownloadBytes / 1MB, 2)
                    $actualMB = [Math]::Round($response.ContentLength / 1MB, 2)
                    throw [System.InvalidOperationException]::new(
                        "GitHub repository archive size ($actualMB MB) exceeds the configured safety limit of $limitMB MB (-MaxTotalSizeMB)."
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
                                "GitHub repository download exceeded the configured safety limit of $limitMB MB (-MaxTotalSizeMB). Download aborted."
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
                        "GitHub returned an empty archive payload for repository '$($RepoInfo.Repository)'."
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
                            throw (New-GitHubDownloadException -RepoInfo $RepoInfo -StatusCode $errStatus -AuthSource $AuthSource -EnvironmentVariable $EnvironmentVariable -DetailMessage 'Redirect response omitted Location header.')
                        }

                        $nextUri = [System.Uri]::new($currentUri, $locationHeader)
                        if (-not (Test-GitHubDownloadHostAllowed -Uri $nextUri))
                        {
                            throw [System.Security.SecurityException]::new(
                                "Security violation: GitHub redirect targeted disallowed host '$($nextUri.Host)'."
                            )
                        }

                        $nextIsApiHost = [string]::Equals($nextUri.Host, 'api.github.com', [System.StringComparison]::OrdinalIgnoreCase)
                        $authNote = if ($nextIsApiHost) { 'target remains api.github.com' } else { 'Authorization header withheld' }
                        Write-Verbose "Following GitHub zipball redirect (HTTP $errStatus) to host '$($nextUri.Host)' ($authNote)."
                        $redirectUri = $nextUri
                    }
                    else
                    {
                        $rlRemaining = $errResp.Headers['X-RateLimit-Remaining']
                        $rlReset = $errResp.Headers['X-RateLimit-Reset']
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

                        throw (New-GitHubDownloadException `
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

                throw (New-GitHubDownloadException `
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
        "GitHub zipball download for '$($RepoInfo.Repository)' exceeded maximum redirect limit ($maxRedirects)."
    )
}

function Get-GitHubRepositoryZipball
{
    <#
    .SYNOPSIS
    Orchestrates the 4-tier GitHub authentication cascade and downloads the repository zipball to DestinationPath:
      Tier 1: -GitHubToken / -GitHubTokenPlaintext (-GHToken)
      Tier 2: $env:GITHUB_TOKEN / $env:GH_TOKEN
      Tier 3: GitHub CLI ('gh auth token')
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
        [System.Security.SecureString]$GitHubToken = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$GitHubTokenPlaintext = $null,

        [Parameter()]
        [bool]$NoInteractive = $false,

        [Parameter()]
        [bool]$IsStdoutMode = $false
    )

    $tokenHandle = $null
    try
    {
        # 1. Resolve Tiers 1-3 token
        $tokenHandle = Resolve-GitHubAccessToken `
            -GitHubToken $GitHubToken `
            -GitHubTokenPlaintext $GitHubTokenPlaintext

        try
        {
            return (Invoke-GitHubZipballHttpDownload `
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

            # 2. Explicit token parameter fails fast (matches v0.8.0 -Password behavior for CI reliability)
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
                $ambientLabel = if ($tokenHandle.Source -eq 'GitHubCli')
                {
                    'GitHub CLI token'
                }
                elseif (-not [string]::IsNullOrWhiteSpace($tokenHandle.EnvironmentVariable))
                {
                    "`$env:$($tokenHandle.EnvironmentVariable)"
                }
                else
                {
                    'ambient GitHub token'
                }
                $noticeMsg = "GitHub returned HTTP $httpStatus for '$($RepoInfo.Repository)' using $ambientLabel. Enter a GitHub Personal Access Token to retry."
                if ($IsStdoutMode) { [Console]::Error.WriteLine($noticeMsg) } else { Write-Host $noticeMsg -ForegroundColor Yellow }
            }

            $promptToken = $null
            try
            {
                $promptToken = Read-ArchiveLensSecretInteractive -Prompt "Enter GitHub Personal Access Token for '$($RepoInfo.Repository)'"
                if ($null -eq $promptToken -or $promptToken.Length -eq 0)
                {
                    throw [System.UnauthorizedAccessException]::new(
                        "No GitHub Personal Access Token was provided for '$($RepoInfo.Repository)'. Operation cancelled."
                    )
                }

                return (Invoke-GitHubZipballHttpDownload `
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