# OpenRouter History

Balance is account-wide. Today, This Week, and This Month come from `/api/v1/key` and cover only the configured API key. This Month is a calendar month, not rolling 30 days.

Add a Management Key in the matching OpenRouter card's Customize view to enable account-wide Yesterday (UTC) and 30 Completed Days (UTC), including billed dollars, tokens, requests, and per-model dollars/tokens. Personal uses `OPENROUTER_MANAGEMENT_KEY` with a private `~/.config/openusage/openrouter-personal-management.json` override. Dev Nalar uses only `~/.config/openusage/openrouter-management.json`, so it cannot accidentally read personal history. This is read-only use of a privileged management credential; never commit it. A management key used as the primary key also enables activity.

The Activity Access row explains missing access without hiding a working balance. History uses the official `/api/v1/activity` endpoint, which covers the previous 30 completed UTC days and excludes today. Reasoning tokens are already included in completion tokens; external BYOK provider charges are not added to billed OpenRouter credits. Empty successful history is measured zero; denied or malformed history is unavailable, not zero.

Because the activity endpoint skips today, the dashboard's Month to Date, Last 7 Days, and custom ranges add today's spend from `/api/v1/key` (the current UTC day, for the configured key only). That keeps month-to-date complete; today's tokens and models are not reported by OpenRouter, so they only appear once the day completes.

Source: https://openrouter.ai/docs/api/api-reference/analytics/get-user-activity

An ordinary inference key returns HTTP 403 on activity. A management key was verified live on 2026-09-14: daily rows matched the Yesterday (UTC) and 30 Completed Days (UTC) values, with dates returned as `yyyy-MM-dd HH:mm:ss` in UTC.
