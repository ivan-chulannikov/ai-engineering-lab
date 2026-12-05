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

## Как рассчитываются токены (версия 0.3.0)

Сборщик определяет границы хода по порядку событий JSONL (`task_started` и `task_complete`), а не по полю `ordinal`, поскольку оно может отсутствовать. Затем суммирует `last_token_usage` всех событий `token_count` внутри этих границ. Один пользовательский ход может включать несколько обращений модели вокруг вызовов инструментов.

Методы расчёта:

1. `sum_last_token_usage_within_turn` — сумма всех доступных обращений модели внутри хода.
2. `cumulative_snapshot_delta` — разница накопительных снимков, если per-response usage недоступен.
3. `final_response_only` — только последний ответ модели. Результат помечается как `partial` и не является полной стоимостью хода.
4. `unavailable` — данные не найдены.

`metrics.token_usage_completeness` показывает полноту: `complete`, `partial` или `unavailable`. Если событие `task_started` отсутствует, сборщик ограничивает диапазон предыдущим `task_complete` или началом сессии и помечает результат как `partial`. Метод и полнота также записываются в `source`. Не сравнивайте `partial`-результаты с полными.
