[CmdletBinding(DefaultParameterSetName = "Latest")]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("A", "B", "baseline", "docs", "custom")]
    [string]$Variant,

    [Parameter(Mandatory = $true)]
    [string]$ExperimentId,

    [Parameter(Mandatory = $true)]
    [string]$ProjectPath,

    [Parameter(Mandatory = $true, ParameterSetName = "BySession")]
    [string]$SessionId,

    [Parameter(Mandatory = $true, ParameterSetName = "Latest")]
    [switch]$Latest,

    [string]$OutputDirectory
)

$ErrorActionPreference = "Stop"
$CollectorVersion = "0.3.0"

function Get-PropertyValue {
    param($Object, [string]$Name)
    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Convert-ToNumber {
    param($Value)
    if ($null -eq $Value) { return $null }
    try { return [double]$Value } catch { return $null }
}

function Get-UsageTotal {
    param($Usage)
    if ($null -eq $Usage) { return $null }
    $input = Convert-ToNumber (Get-PropertyValue $Usage "input_tokens")
    $output = Convert-ToNumber (Get-PropertyValue $Usage "output_tokens")
    $total = Convert-ToNumber (Get-PropertyValue $Usage "total_tokens")
    if ($null -ne $total) { return $total }
    if ($null -ne $input -and $null -ne $output) { return ($input + $output) }
    return $null
}

function Get-SessionFiles {
    $root = Join-Path $HOME ".codex\sessions"
    if (-not (Test-Path $root)) {
        throw "Каталог журналов Codex не найден: $root"
    }
    return @(Get-ChildItem $root -Recurse -File -Filter "rollout-*.jsonl" -ErrorAction SilentlyContinue)
}

function Test-ProjectInLog {
    param([string]$Path, [string]$Project)
    $needle = $Project.Replace("\", "\\")
    # Проверяем только ограниченное число строк заголовка/настроек, не читаем весь журнал.
    $lines = Get-Content -LiteralPath $Path -TotalCount 100
    foreach ($line in $lines) {
        if ($line.IndexOf($needle, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
            return $true
        }
    }
    return $false
}

$resolvedProject = [IO.Path]::GetFullPath($ProjectPath).TrimEnd('\')
if (-not (Test-Path $resolvedProject -PathType Container)) {
    throw "Папка проекта не найдена: $resolvedProject"
}

$sessionFiles = Get-SessionFiles
if ($PSCmdlet.ParameterSetName -eq "BySession") {
    $sessionFile = $sessionFiles | Where-Object { $_.Name -like "*$SessionId*" } | Select-Object -First 1
    if ($null -eq $sessionFile) {
        throw "Сессия $SessionId не найдена в $HOME\.codex\sessions"
    }
} else {
    $candidates = @($sessionFiles | Sort-Object LastWriteTime -Descending)
    $sessionFile = $null
    foreach ($candidate in $candidates) {
        if (Test-ProjectInLog -Path $candidate.FullName -Project $resolvedProject) {
            $sessionFile = $candidate
            break
        }
    }
    if ($null -eq $sessionFile) {
        throw "Не найдена сессия Codex для проекта $resolvedProject. Используйте -SessionId."
    }
}

# Читаем выбранный журнал. Каждый JSONL-ряд — отдельное JSON-событие.
$events = @()
$lineNumber = 0
foreach ($line in Get-Content -LiteralPath $sessionFile.FullName) {
    $lineNumber++
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    try {
        $events += ($line | ConvertFrom-Json)
    } catch {
        Write-Warning "Пропущена некорректная JSON-строка $lineNumber"
    }
}

# Определяем последний завершённый ход.
$taskCompleteEvents = @($events | Where-Object {
    $_.type -eq "event_msg" -and
    (Get-PropertyValue $_.payload "type") -eq "task_complete"
})
if ($taskCompleteEvents.Count -eq 0) {
    throw "В выбранной сессии нет task_complete. Дождитесь завершения ответа Codex."
}
$completeEvent = $taskCompleteEvents[-1]
$completePayload = $completeEvent.payload
$turnId = Get-PropertyValue $completePayload "turn_id"
if (-not $turnId) { $turnId = Get-PropertyValue $completePayload "root_turn_id" }

$completeOrdinal = Convert-ToNumber (Get-PropertyValue $completeEvent "ordinal")
$startEvent = $null
foreach ($event in $events) {
    if ($event.type -ne "event_msg") { continue }
    if ((Get-PropertyValue $event.payload "type") -ne "task_started") { continue }
    $eventTurnId = Get-PropertyValue $event.payload "turn_id"
    $ordinal = Convert-ToNumber (Get-PropertyValue $event "ordinal")
    if ($eventTurnId -eq $turnId -and ($null -eq $completeOrdinal -or $ordinal -le $completeOrdinal)) {
        $startEvent = $event
        break
    }
}

$startOrdinal = if ($null -ne $startEvent) { Convert-ToNumber (Get-PropertyValue $startEvent "ordinal") } else { $null }

# Определяем границы хода по порядку строк JSONL, а не по ordinal:
# в некоторых версиях журнала ordinal отсутствует.
$completeIndex = -1
for ($i = $events.Count - 1; $i -ge 0; $i--) {
    if ($events[$i].type -eq "event_msg" -and
        (Get-PropertyValue $events[$i].payload "type") -eq "task_complete") {
        $completeIndex = $i
        break
    }
}
if ($completeIndex -lt 0) {
    throw "Не удалось определить позицию task_complete в журнале."
}

$startIndex = -1
for ($i = $completeIndex - 1; $i -ge 0; $i--) {
    if ($events[$i].type -eq "event_msg" -and
        (Get-PropertyValue $events[$i].payload "type") -eq "task_started") {
        $startIndex = $i
        break
    }
    # Не пересекаем границу предыдущего завершённого хода.
    if ($events[$i].type -eq "event_msg" -and
        (Get-PropertyValue $events[$i].payload "type") -eq "task_complete") {
        break
    }
}

$turnStartIndex = if ($startIndex -ge 0) { $startIndex } else { -1 }
$turnTokenEvents = @()
for ($i = ($turnStartIndex + 1); $i -le $completeIndex; $i++) {
    if ($events[$i].type -eq "event_msg" -and
        (Get-PropertyValue $events[$i].payload "type") -eq "token_count") {
        $turnTokenEvents += $events[$i]
    }
}

$finalTokenEvent = $null
$previousTokenEvent = $null
$finalInfo = $null
$finalTotal = $null
$previousTotal = $null
foreach ($event in $turnTokenEvents) {
    $finalTokenEvent = $event
}
if ($null -ne $finalTokenEvent) {
    $finalInfo = Get-PropertyValue $finalTokenEvent.payload "info"
    $finalTotal = Get-PropertyValue $finalInfo "total_token_usage"
}

$metrics = @{
    input_tokens = $null
    cached_input_tokens = $null
    output_tokens = $null
    reasoning_tokens = $null
    total_tokens = $null
}
$measurementNotes = New-Object System.Collections.Generic.List[string]
$tokenUsageMethod = "unavailable"
$tokenUsageCompleteness = "unavailable"

$usageKeys = @{
    input_tokens = "input_tokens"
    cached_input_tokens = "cached_input_tokens"
    output_tokens = "output_tokens"
    reasoning_tokens = "reasoning_output_tokens"
    total_tokens = "total_tokens"
}
$usageSums = @{
    input_tokens = [long]0
    cached_input_tokens = [long]0
    output_tokens = [long]0
    reasoning_tokens = [long]0
    total_tokens = [long]0
}
$usageCounts = @{
    input_tokens = 0
    cached_input_tokens = 0
    output_tokens = 0
    reasoning_tokens = 0
    total_tokens = 0
}

foreach ($event in $turnTokenEvents) {
    $info = Get-PropertyValue $event.payload "info"
    $usage = Get-PropertyValue $info "last_token_usage"
    if ($null -eq $usage) { continue }

    foreach ($metricName in $usageKeys.Keys) {
        $sourceName = $usageKeys[$metricName]
        $value = Convert-ToNumber (Get-PropertyValue $usage $sourceName)
        if ($null -ne $value) {
            $usageSums[$metricName] += [long]$value
            $usageCounts[$metricName]++
        }
    }
}

if ($turnTokenEvents.Count -gt 0 -and $usageCounts.total_tokens -gt 0) {
    foreach ($metricName in $usageKeys.Keys) {
        if ($usageCounts[$metricName] -gt 0) {
            $metrics[$metricName] = $usageSums[$metricName]
        }
    }
    $tokenUsageMethod = "sum_last_token_usage_within_turn"
    if ($startIndex -ge 0) {
        $tokenUsageCompleteness = "complete"
        $measurementNotes.Add("Summed last_token_usage from token_count events between task_started and task_complete, using JSONL event order.")
    } else {
        $tokenUsageCompleteness = "partial"
        $measurementNotes.Add("task_started was not found before the selected task_complete. Token usage is bounded by the previous task_complete or session start and may include extra activity.")
    }
} else {
    $measurementNotes.Add("No usable last_token_usage records were found between the selected task boundaries.")
}

# Tool-call events are counted only when represented explicitly in the JSONL event stream.
$callTypes = @("function_call", "mcp_tool_call", "local_shell_call", "custom_tool_call", "web_search_call", "tool_call")
$toolEvents = @()
for ($eventIndex = ($turnStartIndex + 1); $eventIndex -le $completeIndex; $eventIndex++) {
    $event = $events[$eventIndex]
    $payload = $event.payload
    $payloadType = Get-PropertyValue $payload "type"
    $eventTurnId = Get-PropertyValue $payload "turn_id"
    if ($eventTurnId -and $turnId -and $eventTurnId -ne $turnId) { continue }

    if ($event.type -eq "response_item" -and $callTypes -contains $payloadType) {
        $toolEvents += $event
    }
}
$toolCounts = @{}
foreach ($event in $toolEvents) {
    $name = Get-PropertyValue $event.payload "name"
    if (-not $name) { $name = Get-PropertyValue $event.payload "tool_name" }
    if (-not $name) { $name = $event.payload.type }
    if (-not $toolCounts.ContainsKey([string]$name)) { $toolCounts[[string]$name] = 0 }
    $toolCounts[[string]$name]++
}

# Count explicit failed tool outputs only; otherwise preserve null.
$toolErrors = $null
$errorEvents = @($events | Where-Object {
    $_.type -eq "response_item" -and
    (Get-PropertyValue $_.payload "type") -in @("function_call_output", "mcp_tool_call_output", "local_shell_call_output") -and
    (Get-PropertyValue $_.payload "status") -in @("failed", "error")
})
if ($toolEvents.Count -gt 0 -or $errorEvents.Count -gt 0) {
    $toolErrors = $errorEvents.Count
}

$durationMs = Convert-ToNumber (Get-PropertyValue $completePayload "duration_ms")
if ($null -eq $durationMs -and $null -ne $startEvent) {
    $startedAt = Convert-ToNumber (Get-PropertyValue $startEvent.payload "started_at")
    $completedAt = Convert-ToNumber (Get-PropertyValue $completePayload "completed_at")
    if ($null -ne $startedAt -and $null -ne $completedAt) {
        $durationMs = [long](($completedAt - $startedAt) * 1000)
    }
}

$model = $null
$reasoningEffort = $null
foreach ($event in $events) {
    if ($event.type -ne "event_msg") { continue }
    if ((Get-PropertyValue $event.payload "type") -eq "thread_settings_applied") {
        $settings = $event.payload.thread_settings
        if ($settings.model) { $model = $settings.model }
        if ($settings.reasoning_effort) { $reasoningEffort = $settings.reasoning_effort }
    }
    if ((Get-PropertyValue $event.payload "type") -eq "task_started") {
        if ($event.payload.effort) { $reasoningEffort = $event.payload.effort }
    }
}

if ($toolEvents.Count -eq 0) {
    $measurementNotes.Add("No explicit tool-call events were recognized. This does not prove that no tools were used; the Codex log schema may represent actions differently.")
}
if ($null -eq $durationMs) {
    $measurementNotes.Add("Task duration was not available from the recognized start/complete events.")
}

if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path $PSScriptRoot "..\experiments\codex"
}
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null

$safeId = ($ExperimentId -replace '[^a-zA-Z0-9._-]', '-')
$timestamp = (Get-Date).ToUniversalTime().ToString("yyyyMMddTHHmmssZ")
$outputPath = Join-Path $OutputDirectory "$safeId-$Variant-$timestamp.json"

$report = [ordered]@{
    schema_version = "1.0"
    collector_version = $CollectorVersion
    experiment_id = $ExperimentId
    variant = $Variant
    collected_at_utc = (Get-Date).ToUniversalTime().ToString("o")
    provider = "codex"
    model = $model
    reasoning_effort = $reasoningEffort
    project_path = $resolvedProject
    session_id = [IO.Path]::GetFileNameWithoutExtension($sessionFile.Name)
    turn_id = $turnId
    status = "completed"
    metrics = [ordered]@{
        input_tokens = $metrics.input_tokens
        cached_input_tokens = $metrics.cached_input_tokens
        output_tokens = $metrics.output_tokens
        reasoning_tokens = $metrics.reasoning_tokens
        total_tokens = $metrics.total_tokens
        token_usage_completeness = $tokenUsageCompleteness
        duration_ms = $durationMs
        tool_calls = $toolEvents.Count
        tool_call_count_method = "explicit_response_item_events"
        tool_calls_by_type = $toolCounts
        tool_errors = $toolErrors
    }
    measurement_notes = @($measurementNotes)
    source = @{
        log_file_name = $sessionFile.Name
        token_usage_method = $tokenUsageMethod
        token_usage_completeness = $tokenUsageCompleteness
        raw_conversation_copied = $false
    }
}

$json = $report | ConvertTo-Json -Depth 10
Set-Content -LiteralPath $outputPath -Value $json -Encoding UTF8

Write-Host ""
Write-Host "Метрики сохранены:" -ForegroundColor Green
Write-Host $outputPath
Write-Host ""
Write-Host "Сводка:" -ForegroundColor Cyan
Write-Host "Model:       $model"
Write-Host "Input:       $($metrics.input_tokens)"
Write-Host "Cached:      $($metrics.cached_input_tokens)"
Write-Host "Output:      $($metrics.output_tokens)"
Write-Host "Reasoning:   $($metrics.reasoning_tokens)"
Write-Host "Token data:  $tokenUsageCompleteness ($tokenUsageMethod)"
Write-Host "Tool calls:  $($toolEvents.Count)"
Write-Host "Duration:    $durationMs ms"
