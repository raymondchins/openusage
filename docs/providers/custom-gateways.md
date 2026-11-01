# Local Gateway Providers

This fork adds three native usage readers. They only read account usage; none sends inference,
search, payment, or mutation requests. Their API keys use the existing environment reader and
Settings API-key editor, with an optional saved override in `~/.config/openusage/<provider-id>.json`.
Existing exported keys require no new credential copy.

| Provider | ID / Environment | Read-Only Endpoint | Metrics |
| --- | --- | --- | --- |
| Vercel AI Gateway | `vercelgateway` / `AI_GATEWAY_API_KEY` | GET `https://ai-gateway.vercel.sh/v1/credits` | USD balance and total used |
| DeepSeek | `deepseek` / `DEEPSEEK_API_KEY` | GET `https://api.deepseek.com/user/balance` | Account balance (total, topped up, granted). No usage history, so it never appears in Total Spend |
| Kenari | `kenari` / `KENARI_API_KEY` | POST `https://kenari.id/mcp`: `kenari_balance`, `kenari_quota` | PAYG balance, weekly and 30-day plan allowance, all IDR |
| Netra Runtime | `netra` / `NETRARUNTIME_API_KEY` | POST `https://api.netraruntime.com/mcp`: `netra_get_balance`, `netra_list_requests` | Organization wallet balance plus Today, Yesterday, last 30 UTC days (today included), billed USD/model/token breakdown and daily spend chart |

MCP calls accept both JSON and event-stream responses, resolving the JSON-only HTTP 406 problem.
Kenari exposes Rupiah-formatted text rather than a structured quota object; unexpected formats fail
explicitly. A valid balance remains visible with a warning when its separate plan request fails.
Netra balance uses `remaining_credit_nanos / 1e9`; it is the organization wallet shared across API keys,
not this key's spend or a per-key budget. Netra cost uses `cost_nanos / 1e9`; cached tokens are already
part of prompt tokens and are not added twice. Its usage ledger may lag and does not count all failed
requests. Balance and usage load independently; a failed endpoint leaves the other data visible with
a warning. Balance is enabled by default in each card's On Demand section and is never added to spend totals.

Netra returns one ledger row per request with its own timestamp; the reader totals them per UTC day.
One query covers at most 31 days, so each refresh reads today plus the previous 30 UTC days. Today and
Yesterday use UTC boundaries; Last 30 Days, its chart and the extra request/input/output/cached counts
cover the 30 UTC days ending today. Near midnight, "Today" can therefore differ from your local date
(for example, before 07:00 in UTC+7 it still shows the previous local day's usage).

The same daily history feeds the Total Spend periods: 7 Days, Month to Date and custom ranges are summed
from it by UTC day. Month to Date is always complete; custom days older than the 31-day window aren't
available and aren't counted. Requests are deduplicated in memory; no prompts or response content are
requested or stored. Model breakdowns are available from each spend row. A maximum of 2,000 ledger
requests is accepted per refresh; exceeding that limit reports an error rather than partial monthly
totals. Daily history retains normalized model/cost/token counts, not individual request IDs.

CEILING: Kenari reset timestamps are not parsed from its human-readable Indonesian response — move to
a structured quota response when offered. The original provider dashboard remains authoritative.

Live read-only probes succeeded for all three endpoints on 2026-09-14. Keys were not printed or copied
into this repository. Shared Kenari keys cannot read owner balance/quota; use the account owner's key.

References: [Kenari API documentation](https://kenari.id/en/docs/agents),
[Vercel AI Gateway](https://vercel.com/docs/ai-gateway).

## Anthropic API (Console organization)

`Anthropic API · Nalarx` (`anthropic-api-nalarx` / `ANTHROPIC_ADMIN_KEY_NALARX`) reads the organization's
Usage and Cost Admin API (GET `/v1/organizations/cost_report` and `/usage_report/messages`) with an Admin
API key. Ordinary API keys are rejected with HTTP 401, and individual (personal) Console accounts can't
create Admin keys, so a personal org can't be tracked this way. Anthropic exposes no credit balance:
Monthly Credit is the configured $500 limit minus this UTC calendar month's reported cost, resetting on the
1st. Today, Yesterday, Last 30 Days, the trend and model breakdown come from the same reports (UTC days,
about 5 minutes of lag) and count toward API Cost. The card defaults to `Observed`.
