# Personal Local Build

Vercel Credits shows lifetime used against balance plus lifetime used from `/v1/credits`.
This is labeled total credits, not purchased credits (promotional credits may be included).
An account with no positive total has no invented meter. The paid 30-day report is not used
to derive this credit bar.

The dashboard hides unavailable metrics after a successful provider response, while retaining
initial placeholders and provider errors. Saved metric selections are unchanged, so returning
metrics automatically reappear. Local Cost remains local-log cost attribution, not subscription
payments. API Cost separately aggregates billed Vercel, Netra and OpenRouter usage for 30 completed
UTC days (excluding today); missing history is excluded, never counted as zero. Per-provider rows
open the model breakdown. Account-wide gateway data can overlap key-scoped Netra data if traffic
was routed through both; the API chart is provider attribution, not a reconciled bank statement.

Vercel report queries cost $0.005 each. With the explicit `openusage.vercelPaidReportsEnabled`
preference, a process-shared private disk cache limits paid attempts to one per 24 hours, including
failures and forced refreshes. Ordinary credit-balance reads keep their regular cadence. The report
shows its UTC date range. Disable the preference to stop future paid report reads.

OpenRouter Today/This Week/This Month are key-scoped. Personal OpenRouter reads the shared/login-shell
environment and defaults to Mine; OpenRouter · Dev Nalar reads the isolated OpenRouter config files
and defaults to Observed. Existing observed assignments migrate to the Dev Nalar runtime once.
Account history needs a separate Management Key in the matching card; personal and work history keys
also use isolated sources. Never put keys into chat or source. Without this key, the card explicitly
reports that history is unavailable. Vercel reporting covers the account; Netra reporting covers its API key.

Run `script/build_and_run.sh` to build and launch the native app from `dist/`.
The local bundle identifier is `com.raymondchins.openusage.dev`; no release is
published and no updater feed is included. Analytics and crash-report transport
are disabled at the token source in this fork, including environment overrides.
Provider requests still go to their respective services. Original provider
credentials remain outside this repository and must never be committed.

Build requires an Apple Development identity before stopping the running app.
Ad-hoc signing and the experimental local self-signed certificate are refused:
although the local certificate preserves the designated requirement, a two-build
check confirmed that macOS XARA still uses per-binary cdhash partitions and prompts
again. The current installed dev build remains usable after approval, but future
builds require Apple Development by default. For an explicitly approved batched
local UI build, `ALLOW_LOCAL_SIGNING=1 script/build_and_run.sh run` permits the
existing local certificate, with a warning that Keychain can prompt again. No global
certificate trust or provider credential ACL was weakened.

A pinned Today / 7 Days / 30 Days / MTD / custom-range selector sits above the cost-scope tabs and
controls all three donut charts. Total Cost combines available local estimates
and API costs with an explicit overlap/reporting-window caveat; it is not a bill.
7 Days sums today and six previous dates from retained daily history, using local
dates for local providers and UTC for API providers. Providers without daily cost
history are excluded rather than substituting monthly totals. The 30-day API
reports still exclude today, unlike local-log windows; the chart discloses this.
Total Cost / Local Cost / API Cost tabs sit above the Overview / Detail tabs.
Overview shows one compact entry per displayed provider: two text lines and a thin
remaining-quota bar where a limit exists. It selects the lowest remaining fraction,
or balance/usage when quota is unavailable. Warnings flag errors or stale snapshots.
The full-width tabs have no visible field label. Overview includes the reported
subscription plan. Detail shows all original provider cards without a dropdown;
clicking an overview entry switches to Detail and targets its provider card.
Overview reuses existing snapshots without extra paid requests. MTD and custom ranges use retained
daily history; providers without it are excluded instead of being shown as zero. OpenRouter's
management-key activity feed supplies completed UTC-day history.

Overview cards without a quota follow the selected period. In Mine, a provider with a limit or
balance keeps showing that; a provider without one (Claude/Codex while their
quota is unavailable) shows the selected period's spend and tokens — the same numbers as its row
in the donut legend. In Observed, wallet balances stay prominent with selected-period spend underneath;
other cards follow the period. Netra labels its balance Organization Balance and its plan Shared Wallet.
A period with nothing recorded reads
"No data" for that period instead of falling back to Today. Sources that only cover completed UTC
days (OpenRouter history; Vercel's 30-day report) are labeled "Excl. Today". Vercel Usage only
reports its current billing cycle, so with MTD selected it shows "Billing Cycle", not MTD. The
custom-range calendar only offers dates inside retained history (today plus the previous 30 days);
an older saved range is labeled "Partial".

When Antigravity omits its plan, `openusage.antigravityPlanLabel` supplies the
user-confirmed local label (Pro on this machine). A nonempty API plan takes
precedence; the fallback is not API verification of the subscription tier.
Overview prioritizes the provider-wide Weekly quota when available, then other
seven-day limits, then the tightest remaining quota. Session/credit fallbacks keep
their actual labels; detailed model-specific quotas remain in Detail.
# Personal And Observed Dashboards

The top dashboard switch separates personal usage (`Mine`) from office accounts and gateways
(`Observed`). Settings → Provider Scopes assigns providers; Settings → Dashboard Overview chooses
whether each scope prioritizes limits or spend. Mine defaults to Limits and Observed defaults to Spend.
Assignments only change dashboard grouping and totals; provider credentials remain in their existing
local credential stores. Dragging an Overview card reorders that provider in both Overview and Detail.

`Vercel Usage` reads the existing local Vercel CLI session and shows Pro included-credit consumption,
on-demand charges, and the main resource cost lines. It uses the team's billing cycle (for example the
7th to the 7th), not the calendar month, so the credit left and reset match Vercel's Usage page; if the
cycle can't be read, the card shows an error instead of guessing. The `Netra Runtime · Dev Nalar` card uses its own
credential file and defaults to `Observed`, so it never shares the personal Netra card's API key. Both cards read the
organization wallet balance exposed by `netra_get_balance`; the wallet itself is shared across keys.
The Dev Nalar card shows that balance only: its key logs thousands of requests a day, more than the
per-request ledger reader can page through on each refresh, so it skips usage history.

Keys missing from the process and login-shell environment also resolve from `~/.claude/.credentials.shared`
(plain `KEY=value` lines). The shell profile loads that file only for TTY terminals, so the app reads it
directly instead of relying on the login-shell capture.
