# OpenRouter

Tracks [OpenRouter](https://openrouter.ai) credit balance and spend for two isolated accounts:
`OpenRouter` is personal (`Mine`), while `OpenRouter · Dev Nalar` is the work account (`Observed`).

## What it tracks

| Metric | Meaning |
|---|---|
| Credits | Lifetime spend against the credits you've purchased (a dollar meter) |
| Balance | Prepaid credits remaining |
| Today | Spend so far today |
| This Week | Spend so far this week |
| This Month | Spend so far this month |
| Key Limit | Spend in the current limit window against this key's cap — shown only when the key has one configured |
| Yesterday (UTC) / 30 Completed Days (UTC) | Account-wide billed spend, tokens and requests — needs a Management Key (see [OpenRouter History](../openrouter-history.md)) |

Today, This Week and This Month use UTC days and cover only the configured API key. Without a Management Key, OpenRouter has no daily history, so it is left out of the dashboard's Month to Date, Last 7 Days and custom-range totals.

OpenUsage shows the reported tier (such as "Pay as you go" or "Free tier") beside the provider name.

## Where credentials come from

Unlike the other providers, OpenRouter has no companion app or CLI that leaves a credential on your
machine, so you supply an API key. Create one at [openrouter.ai/keys](https://openrouter.ai/keys).
The personal card reads `OPENROUTER_API_KEY` from the process/login-shell environment (including the
shared credential loader). The Dev Nalar card reads `~/.config/openusage/openrouter.json`; it never
falls back to the personal environment key.

Each card can also save a private override from its Customize → API Key section:

1. **Personal:** `~/.config/openusage/openrouter-personal.json`; otherwise the app uses
   `OPENROUTER_API_KEY` (then `OPENROUTER_KEY`) from the login-shell environment.
2. **Dev Nalar:** `~/.config/openusage/openrouter.json` only.

Config files accept JSON:

```json
{ "apiKey": "sk-or-v1-..." }
```

A plain-text file containing just the key also works. On launch the app reads the login shell's
environment, so the personal key is available when the app starts from Finder or the Dock. Removing
a personal saved override falls back to the environment key; the Dev Nalar card has no environment
fallback by design.

## Troubleshooting

- **"No OpenRouter API key"** — add the key in Settings → API Keys (or the config file / env var), then refresh.
- **"API key invalid"** — the key was rejected (401/403). Check or recreate it at openrouter.ai/keys.

## Under the hood

Two REST calls with a `Bearer` token against `https://openrouter.ai/api/v1`:

- `GET /credits` — account-wide `total_credits` and `total_usage`; the Credits meter and Balance come
  from these. Required for a usable snapshot.
- `GET /key` — best-effort: the tier, daily/weekly/monthly spend, and an optional per-key cap
  (`limit` minus `limit_remaining` for the current window). If this call fails, the balance still
  renders from `/credits`.

A period spend of `$0.00` is shown as a real, measured zero (the API reports it directly) rather than
"No data". Credit values may be up to ~60 seconds stale on OpenRouter's side.
