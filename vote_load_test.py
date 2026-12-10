"""Send 1,000 cast_vote requests to a local Supabase test project."""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from functools import partial
import http.client
import json
import math
import os
from time import perf_counter


REQUEST_COUNT = 1_000
STUDENT_PREFIX = "loadtest-"
STUDENT_NAME = "부하테스트"


def print_seed_sql():
    print(f"""begin;

insert into public.students (sid, name)
select '{STUDENT_PREFIX}' || lpad(n::text, 4, '0'), '{STUDENT_NAME}'
from generate_series(1, {REQUEST_COUNT}) as students(n)
on conflict (sid) do nothing;

insert into public.rounds (title, candidates, status)
values ('부하 테스트', '["테스트 후보"]'::jsonb, 'open')
returning id;

commit;""")


def submit_vote(number, *, port, round_id, headers):
    student_id = f"{STUDENT_PREFIX}{number:04d}"
    body = json.dumps({
        "p_round": round_id,
        "p_sid": student_id,
        "p_name": STUDENT_NAME,
        "p_code": "",
        "p_device": student_id,
        "p_candidate": 0,
    }).encode("utf-8")

    start = perf_counter()
    try:
        with closing(http.client.HTTPConnection("127.0.0.1", port, timeout=10)) as connection:
            connection.request("POST", "/rest/v1/rpc/cast_vote", body=body, headers=headers)
            response = connection.getresponse()
            if not 200 <= response.status < 300:
                return "http", f"HTTP {response.status}", perf_counter() - start
            result = json.loads(response.read())
    except (OSError, http.client.HTTPException) as exc:
        return "connection", type(exc).__name__, perf_counter() - start
    except ValueError:
        return "invalid", "JSON 해석 실패", perf_counter() - start

    elapsed = perf_counter() - start
    if isinstance(result, dict):
        if result.get("ok") is True:
            return "accepted", "", elapsed
        if result.get("ok") is False:
            return "rejected", str(result.get("msg") or "사유 없음"), elapsed
    return "invalid", "투표 응답 형식 오류", elapsed


def main():
    parser = argparse.ArgumentParser(description="로컬 Supabase에 투표 요청 1,000건을 전송합니다.")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--seed-sql", action="store_true", help="가상 학생과 새 테스트 라운드를 만드는 SQL 출력")
    mode.add_argument("--round", type=int, metavar="ID", help="열린 테스트 라운드 ID")
    parser.add_argument("--port", type=int, default=54321, help="로컬 Supabase API 포트 (기본 54321)")
    parser.add_argument("--workers", type=int, default=10, help="동시 요청 수 (기본 10, 범위 1~50)")
    args = parser.parse_args()

    if args.seed_sql:
        print_seed_sql()
        return 0
    if args.round < 1:
        parser.error("라운드 ID는 양의 정수여야 합니다.")
    if not 1 <= args.port <= 65535:
        parser.error("포트는 1~65535 범위여야 합니다.")
    if not 1 <= args.workers <= 50:
        parser.error("동시 요청 수는 1~50 범위여야 합니다.")

    key = os.environ.get("SUPABASE_KEY", "").strip()
    if not key:
        parser.error("SUPABASE_KEY 환경 변수에 로컬 공개 키를 설정하세요.")
    headers = {"Content-Type": "application/json", "apikey": key}
    if key.startswith("eyJ"):
        headers["Authorization"] = f"Bearer {key}"

    send = partial(submit_vote, port=args.port, round_id=args.round, headers=headers)
    counts = Counter()
    reasons = Counter()
    latencies = []
    start = perf_counter()
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for category, detail, latency in pool.map(send, range(1, REQUEST_COUNT + 1)):
            counts[category] += 1
            if detail:
                reasons[detail] += 1
            latencies.append(latency * 1_000)
    elapsed = perf_counter() - start

    latencies.sort()
    p95 = latencies[math.ceil(len(latencies) * 0.95) - 1]
    print(f"요청 {sum(counts.values()):,}건 · 동시 요청 최대 {args.workers}건")
    print(f"성공 {counts['accepted']:,}건 · 투표 거절 {counts['rejected']:,}건 · "
          f"HTTP 오류 {counts['http']:,}건 · 연결 오류 {counts['connection']:,}건 · "
          f"응답 형식 오류 {counts['invalid']:,}건")
    print(f"총 {elapsed:.2f}초 · 초당 {REQUEST_COUNT / elapsed:.1f}건 · P95 {p95:.1f} ms")
    for reason, count in reasons.most_common():
        print(f"  {count:,}건  {reason}")
    return 0 if counts["accepted"] == REQUEST_COUNT else 1


if __name__ == "__main__":
    raise SystemExit(main())
