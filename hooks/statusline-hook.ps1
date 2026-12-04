# Claude Code statusLine command for Windows: stores rate_limits for the Usage Widget. Prints nothing.
$in = [Console]::In.ReadToEnd() | ConvertFrom-Json
if ($in.rate_limits) {
    $dir = Join-Path $HOME ".claude\usage-widget"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $t = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() / 1000
    $tmp = Join-Path $dir "rate_limits.json.tmp"
    @{ t = $t; rate_limits = $in.rate_limits } | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8 -Path $tmp
    Move-Item -Force -Path $tmp -Destination (Join-Path $dir "rate_limits.json")
}
exit 0
