# Measuring latency and AI cost

amoo always writes OpenTelemetry traces to a local OTLP/JSON file (see [telemetry.md](telemetry.md));
point `AMOO_TELEMETRY_DIR` at a fresh directory per benchmark run so runs don't mix. Run the same
fixture scenario and versions for every comparison.

For iOS flows with `dismiss_system_dialogs`, `scripts/bench/cli-bench.py run` collects
SpringBoard read timings from each run’s `report.json`. The scenario JSON includes
`springboard_reads`, `springboard_read_p50_ms` and `springboard_read_max_ms`.
The baseline comparison includes the median when both runs have samples. Contended
runs are excluded. A missing measurement stays absent from the sample set, while a
measured zero counts. These timings cover the query itself, excluding dismissal
and the wait for an alert to close.

`Tooling/benchmarks/` holds the ad-hoc harness and span analyzers used to gather these numbers:

- `bench.sh <label> <amoo-binary> <platform> <device> <flow> [runs]` — starts the environment,
  runs a recorded flow N times, writes telemetry + `usage report` under `bench-<label>/` next to
  the script, and tears the environment down. Write each run to a fresh directory; the
  outputs (env-up json, flow logs, `report.json`) are scratch and should not be committed.
- `spans.py <telemetry-dir>` — per-span-name duration aggregate (count, p50, total) from OTLP JSON.
- `ab.py <telemetry-dir>` — the same, with a 95th percentile, for A/B comparisons.
- `tapbreak.py <telemetry.jsonl>` — duration of one span broken into its subtree leaves.
- `tapsum.py <telemetry.jsonl>` — per-root-span subtree totals and leaf breakdown.

Each `execute_tool` span carries duration, success, response and inline-image bytes, image
dimensions and observed element counts; child spans break the time down into device-queue wait,
companion RPCs (with the companion's own `amoo.companion.server_ms`), hierarchy reads and
subprocesses. Spans omit arguments, hierarchy values and secrets.

Use at least 20 repetitions each of screen orientation, form filling, a list-row swipe, a permission
dialog, WebView inspection and recording/export. Separate cold setup from warm execution. Record
platform, device model/OS, toolchain, commit, warm-up policy and successes/skips. Run strict fixture
smoke first so a fast failing tool is not mistaken for an optimization.

The AI client owns model calls and token accounting. Record actual input/output/image tokens,
retries and task success from that client next to these host measurements. Compare full versus
`AMOO_TOOL_PROFILE=drive`, compact queries versus full trees, inline versus artifact-only
screenshots, and known action/assertion sequences through `amoo flow`. Bytes are transport measurements, not tokenizer or image-token estimates. Do not
claim a percentage token improvement from byte savings alone.
