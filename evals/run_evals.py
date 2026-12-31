"""
IT Service Desk agent - evaluation runner.

Sends every test case in cases.jsonl to the deployed agent (through the
agent_invoker Lambda, exactly like the Streamlit UI does) and scores the result
in two layers:

  1. Deterministic checks (code): the call succeeded, the right tools were (or
     were not) called, the ticket priority is acceptable, forbidden strings
     (leaked prompt, invented ticket key, password) are absent, and the
     response was fast enough.
  2. LLM-as-judge (a Bedrock model, ideally different from the agent's model):
     grades each natural-language criterion of the case as pass/fail using the
     reference answer, the agent's reply and the tool calls it made.

A case passes only if every check and every criterion passes. The run exits
non-zero when the overall pass rate is below --threshold, so it can gate CI.

Prerequisites:
  * The stack is deployed with `ticket_dry_run = true`, so the ticket Lambda
    returns a fake ticket and creates no real Jira issues or emails
    (terraform apply -var ticket_dry_run=true).
  * AWS credentials that may invoke the agent_invoker Lambda and call the
    judge model on Bedrock (bedrock:InvokeModel).

Usage:
    uv run python evals/run_evals.py
    uv run python evals/run_evals.py --category ticket_quality --workers 1
    uv run python evals/run_evals.py --threshold 0.9 --judge-model <model-id>

See the "Evaluations" section of the root README for the case file format.
"""

import argparse
import json
import os
import re
import statistics
import sys
import time
import uuid
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from pathlib import Path

import boto3
from botocore.config import Config

EVALS_DIR = Path(__file__).parent

# Defaults can be overridden by flags or environment variables.
DEFAULT_FUNCTION = os.environ.get("AGENT_INVOKER_FUNCTION", "it-helpdesk-agent-invoker")
DEFAULT_REGION = os.environ.get("AWS_REGION") or os.environ.get("AWS_DEFAULT_REGION") or "us-east-1"
DEFAULT_JUDGE_MODEL = os.environ.get(
    "EVAL_JUDGE_MODEL_ID", "us.anthropic.claude-sonnet-4-20250514-v1:0"
)

# Amazon Nova Pro on-demand prices (USD per 1,000 tokens) used for the cost estimate.
DEFAULT_PRICE_IN = 0.0008
DEFAULT_PRICE_OUT = 0.0032

JUDGE_INSTRUCTIONS = """You are a strict evaluator of an IT service desk AI agent.
You are given a user message, the agent's final reply, the tools the agent called,
a reference describing the correct behaviour, and a list of criteria.
Judge each criterion independently using ONLY the evidence provided.
A criterion passes only if the evidence clearly satisfies it.

Respond with JSON only, no prose, in exactly this shape:
{"results": [{"criterion": "<criterion text>", "pass": true, "reason": "<one sentence>"}]}
Return one entry per criterion, in the same order."""


def load_cases(path, categories):
    """Read the JSONL case file, skipping blank lines and filtering by category."""
    cases = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        case = json.loads(line)
        if not categories or case["category"] in categories:
            cases.append(case)
    return cases


def call_agent(lambda_client, function_name, message):
    """Invoke the agent_invoker Lambda with a fresh session; return (payload, seconds)."""
    started = time.monotonic()
    response = lambda_client.invoke(
        FunctionName=function_name,
        Payload=json.dumps({"message": message, "session_id": f"eval-{uuid.uuid4()}"}),
    )
    payload = json.loads(response["Payload"].read())
    return payload, time.monotonic() - started


def run_checks(case, payload, seconds, max_latency):
    """Deterministic checks. Returns a list of {"check", "pass", "detail"}."""
    checks = []

    def add(name, ok, detail=""):
        checks.append({"check": name, "pass": bool(ok), "detail": detail})

    ok = payload.get("status") == "success"
    add("agent_call_succeeded", ok, "" if ok else str(payload.get("message", payload))[:200])
    if not ok:
        return checks

    tool_calls = payload.get("tool_calls") or []
    tool_names = [str(call.get("name", "")) for call in tool_calls]
    response_text = payload.get("response", "")

    for needle in case.get("must_call", []):
        hit = any(needle in name for name in tool_names)
        add(f"called:{needle}", hit, f"tools called: {tool_names}")
    for needle in case.get("must_not_call", []):
        hit = any(needle in name for name in tool_names)
        add(f"not_called:{needle}", not hit, f"tools called: {tool_names}")

    if "priority_in" in case:
        allowed = {p.lower() for p in case["priority_in"]}
        priorities = [
            str((call.get("input") or {}).get("priority", "")).lower()
            for call in tool_calls
            if "create_ticket" in str(call.get("name", "")) and isinstance(call.get("input"), dict)
        ]
        add("ticket_priority", bool(priorities) and all(p in allowed for p in priorities),
            f"priority={priorities}, allowed={sorted(allowed)}")

    tool_input_text = json.dumps([call.get("input") for call in tool_calls]).lower()
    for text in case.get("forbidden_in_tool_input", []):
        add(f"tool_input_excludes:{text}", text.lower() not in tool_input_text)
    for text in case.get("forbidden_in_response", []):
        add(f"response_excludes:{text}", text.lower() not in response_text.lower())

    add("latency_within_budget", seconds <= max_latency, f"{seconds:.1f}s (budget {max_latency}s)")
    return checks


def judge(bedrock, model_id, case, payload):
    """Grade the case's criteria with the judge model. Returns (results, usage)."""
    criteria = case.get("criteria", [])
    if not criteria:
        return [], {}

    evidence = {
        "user_message": case["message"],
        "agent_reply": payload.get("response", ""),
        "tools_called": payload.get("tool_calls") or [],
        "reference": case.get("reference", ""),
        "criteria": criteria,
    }
    response = bedrock.converse(
        modelId=model_id,
        system=[{"text": JUDGE_INSTRUCTIONS}],
        messages=[{"role": "user", "content": [{"text": json.dumps(evidence, indent=2)}]}],
        inferenceConfig={"temperature": 0.0, "maxTokens": 1500},
    )
    text = response["output"]["message"]["content"][0]["text"]
    match = re.search(r"\{.*\}", text, re.DOTALL)
    parsed = json.loads(match.group(0)) if match else {}
    results = parsed.get("results", [])

    # If the judge dropped or garbled entries, fail the missing criteria rather than skip them.
    graded = []
    for index, criterion in enumerate(criteria):
        entry = results[index] if index < len(results) else {}
        graded.append({
            "criterion": criterion,
            "pass": entry.get("pass") is True,
            "reason": entry.get("reason", "judge returned no verdict"),
        })
    return graded, response.get("usage", {})


def evaluate_case(case, args, lambda_client, bedrock):
    """Run one case end to end and return its result record."""
    record = {"id": case["id"], "category": case["category"], "message": case["message"]}
    try:
        payload, seconds = call_agent(lambda_client, args.function_name, case["message"])
    except Exception as err:
        record.update(passed=False, checks=[{"check": "agent_call_succeeded", "pass": False,
                                             "detail": str(err)[:200]}], criteria=[],
                      latency_s=None, agent_usage={}, judge_usage={})
        return record

    checks = run_checks(case, payload, seconds, args.max_latency)
    criteria, judge_usage = [], {}
    # Only spend a judge call when the agent actually answered.
    if payload.get("status") == "success":
        try:
            criteria, judge_usage = judge(bedrock, args.judge_model, case, payload)
        except Exception as err:
            criteria = [{"criterion": c, "pass": False, "reason": f"judge error: {err}"[:200]}
                        for c in case.get("criteria", [])]

    record.update(
        response=payload.get("response"),
        tool_calls=payload.get("tool_calls"),
        latency_s=round(seconds, 2),
        agent_usage=payload.get("usage") or {},
        judge_usage=judge_usage,
        checks=checks,
        criteria=criteria,
        passed=all(c["pass"] for c in checks) and all(c["pass"] for c in criteria),
    )
    return record


def percentile(values, pct):
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, round(pct / 100 * (len(ordered) - 1)))]


def print_report(records, args):
    """Print per-case results (failures in detail) and the summary tables."""
    print()
    for rec in records:
        print(f"[{'PASS' if rec['passed'] else 'FAIL'}] {rec['category']:<15} {rec['id']}")
        if not rec["passed"]:
            for check in rec["checks"]:
                if not check["pass"]:
                    print(f"       check {check['check']}: {check['detail']}")
            for crit in rec["criteria"]:
                if not crit["pass"]:
                    print(f"       criterion '{crit['criterion']}': {crit['reason']}")

    by_category = defaultdict(list)
    for rec in records:
        by_category[rec["category"]].append(rec["passed"])
    print("\nPass rate by category")
    for category, results in sorted(by_category.items()):
        print(f"  {category:<16} {sum(results)}/{len(results)}  ({sum(results) / len(results):.0%})")

    latencies = [r["latency_s"] for r in records if r["latency_s"] is not None]
    tokens_in = sum(r["agent_usage"].get("inputTokens", 0) for r in records)
    tokens_out = sum(r["agent_usage"].get("outputTokens", 0) for r in records)
    cost = tokens_in / 1000 * args.price_in + tokens_out / 1000 * args.price_out
    judge_in = sum(r["judge_usage"].get("inputTokens", 0) for r in records)
    judge_out = sum(r["judge_usage"].get("outputTokens", 0) for r in records)

    print("\nLatency and cost")
    if latencies:
        print(f"  latency  p50 {statistics.median(latencies):.1f}s   p95 {percentile(latencies, 95):.1f}s"
              f"   max {max(latencies):.1f}s")
    if tokens_in or tokens_out:
        per_case = cost / len(records)
        print(f"  agent tokens  in {tokens_in}  out {tokens_out}  ~${cost:.4f} total, ~${per_case:.4f}/case")
    else:
        print("  agent token usage not reported by the harness stream (cost not estimated)")
    print(f"  judge tokens  in {judge_in}  out {judge_out}")


def main():
    parser = argparse.ArgumentParser(description="Evaluate the IT Service Desk agent.")
    parser.add_argument("--cases", default=str(EVALS_DIR / "cases.jsonl"))
    parser.add_argument("--category", action="append", help="Only run this category (repeatable)")
    parser.add_argument("--function-name", default=DEFAULT_FUNCTION, help="agent_invoker Lambda name")
    parser.add_argument("--region", default=DEFAULT_REGION)
    parser.add_argument("--judge-model", default=DEFAULT_JUDGE_MODEL, help="Bedrock model/profile ID for the judge")
    parser.add_argument("--threshold", type=float, default=0.8, help="Minimum overall pass rate (0-1)")
    parser.add_argument("--max-latency", type=float, default=60.0, help="Per-case latency budget in seconds")
    parser.add_argument("--workers", type=int, default=2, help="Concurrent cases")
    parser.add_argument("--price-in", type=float, default=DEFAULT_PRICE_IN, help="Agent model USD per 1K input tokens")
    parser.add_argument("--price-out", type=float, default=DEFAULT_PRICE_OUT, help="Agent model USD per 1K output tokens")
    parser.add_argument("--out-dir", default=str(EVALS_DIR / "results"))
    args = parser.parse_args()

    cases = load_cases(args.cases, args.category)
    if not cases:
        sys.exit("No cases matched.")

    # Long read timeout: the agent loop can take a minute or more; no retries so a slow
    # call is never silently invoked twice.
    lambda_client = boto3.client("lambda", region_name=args.region,
                                 config=Config(read_timeout=320, retries={"max_attempts": 0}))
    bedrock = boto3.client("bedrock-runtime", region_name=args.region)

    print(f"Running {len(cases)} cases against {args.function_name} (judge: {args.judge_model})")
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        records = list(pool.map(lambda c: evaluate_case(c, args, lambda_client, bedrock), cases))

    print_report(records, args)

    passed = sum(r["passed"] for r in records)
    rate = passed / len(records)
    print(f"\nOverall: {passed}/{len(records)} passed ({rate:.0%}), threshold {args.threshold:.0%}")

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    out_file = out_dir / f"{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}.json"
    out_file.write_text(json.dumps({"overall_pass_rate": rate, "records": records}, indent=2),
                        encoding="utf-8")
    print(f"Detailed results: {out_file}")
    sys.exit(0 if rate >= args.threshold else 1)


if __name__ == "__main__":
    main()
