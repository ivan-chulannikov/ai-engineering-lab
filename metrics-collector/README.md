# Metrics Collector (Codex)

## Требования

- Windows PowerShell 5.1 или PowerShell 7
- Codex CLI / Codex app, сохраняющий сессии в `$HOME\.codex\sessions`

## Команды

Автоматически выбрать самую свежую сессию, в журнале которой найден путь проекта:

```powershell
.\collect.ps1 -Variant A -ExperimentId "context-test-001" -ProjectPath "C:\Users\ivan\Documents\ai-review-platform" -Latest
```

Указать сессию явно:

```powershell
.\collect.ps1 -Variant A -ExperimentId "context-test-001" -ProjectPath "C:\Users\ivan\Documents\ai-review-platform" -SessionId "SESSION-GUID"
```

Указать другой каталог результатов:

```powershell
.\collect.ps1 -Variant B -ExperimentId "auth-docs-001" -ProjectPath "C:\work\ai-review-platform" -Latest -OutputDirectory "C:\work\results"
```

## JSON-поля

```json
{
  "schema_version": "1.0",
  "collector_version": "0.1.0",
  "experiment_id": "context-test-001",
  "variant": "A",
  "provider": "codex",
  "model": "gpt-6.1-sol",
  "reasoning_effort": "low",
  "project_path": "C:\\work\\ai-review-platform",
  "session_id": "session-id",
  "turn_id": "turn-id",
  "status": "completed",
  "metrics": {
    "input_tokens": 0,
    "cached_input_tokens": 0,
    "output_tokens": 0,
    "reasoning_tokens": 0,
    "total_tokens": 0,
    "duration_ms": 0,
    "tool_calls": 0,
    "tool_call_count_method": "explicit_response_item_events",
    "tool_calls_by_type": {},
    "tool_errors": null
  },
  "measurement_notes": [],
  "source": {
    "log_file_name": "rollout-....jsonl",
    "token_usage_method": "cumulative_snapshot_delta",
    "raw_conversation_copied": false
  }
}
```

`null` означает, что показатель не удалось достоверно извлечь. Не интерпретируйте его как ноль.
