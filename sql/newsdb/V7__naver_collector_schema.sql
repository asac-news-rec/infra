-- 네이버 뉴스 수집 전환: 기사 출처 칸 3개 + 수집 대기열·수집 상태 표 2개 (infra 이슈 #107, 요청: 백엔드 태원 님).
-- 기존 가상 뉴스 생성기를 네이버 실제 뉴스 수집기로 바꾸면서, 기사마다 "어디서 온 기사인지"를 남기고
-- 수집 진행 상태를 PostgreSQL에 저장한다(이전 생성기의 JSONL·PVC 대신).
--
-- Flyway 버전 파일 형식. Flyway 도입 전이라(#61) 사람이 psql -1로 한 번 적용한다.
-- 실행: postgres 계정(테이블 소유자), 배스천에서 Auth Proxy(127.0.0.1:5433) 경유. 파일 안에 비밀번호는 없다.
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -v ON_ERROR_STOP=1 -1 -f V7__naver_collector_schema.sql
-- 다시 실행해도 된다(IF NOT EXISTS). 기존 기사의 새 칸은 NULL로 남고, 내부 기사 ID(id)는 그대로 쓴다.
-- NULL 허용 칸 추가는 기존 행을 다시 쓰지 않아 빠르다. 다른 작업이 표를 잡고 있으면 5초 뒤 포기하고 전체가 취소된다(lock_timeout).
-- 원본 ID는 앞자리 0을 지키려고 TEXT로 저장한다.
--
-- 적용 순서: V7(이 파일) → V8(원본 식별자 UNIQUE 인덱스, psql -1 없이 단독 실행) → V9(news_app 권한).
--
-- 롤백(postgres로, psql -1, 수집 데이터가 쌓이기 전에만. V9·V8을 먼저 되돌린다):
--   DROP TABLE IF EXISTS public.news_collection_jobs, public.news_collector_state;
--   ALTER TABLE public.news_articles
--       DROP COLUMN IF EXISTS source_article_id,
--       DROP COLUMN IF EXISTS source_publisher_id,
--       DROP COLUMN IF EXISTS source;

-- 태원 님이 #107에 준 001_schema.sql 그대로. BEGIN/COMMIT은 psql -1이 대신한다(SET LOCAL도 그 트랜잭션 안에서 유효).
SET LOCAL lock_timeout = '5s';

-- 1. 기사 출처 칸: 수집 플랫폼(현재 'naver'), 네이버 언론사 ID, 네이버 원본 기사 ID
ALTER TABLE public.news_articles
    ADD COLUMN IF NOT EXISTS source TEXT,
    ADD COLUMN IF NOT EXISTS source_publisher_id TEXT,
    ADD COLUMN IF NOT EXISTS source_article_id TEXT;

-- 2. 수집 대기열: 원본 식별자별 단계 결과·재시도·작업 임대(lease)
CREATE TABLE IF NOT EXISTS public.news_collection_jobs (
    source TEXT NOT NULL,
    source_publisher_id TEXT NOT NULL,
    source_article_id TEXT NOT NULL,
    listing_payload JSONB NOT NULL CHECK (jsonb_typeof(listing_payload) = 'object'),
    detail_payload JSONB CHECK (jsonb_typeof(detail_payload) = 'object'),
    record_payload JSONB CHECK (jsonb_typeof(record_payload) = 'object'),
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'processing', 'retry', 'done', 'dead')),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    max_attempts INTEGER NOT NULL DEFAULT 5 CHECK (max_attempts > 0),
    next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    lease_token UUID,
    lease_until TIMESTAMPTZ,
    last_run_id TEXT,
    last_error TEXT,
    first_seen_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    finished_at TIMESTAMPTZ,
    PRIMARY KEY (source, source_publisher_id, source_article_id),
    CHECK (
        (status = 'processing' AND lease_token IS NOT NULL AND lease_until IS NOT NULL)
        OR (status <> 'processing' AND lease_token IS NULL AND lease_until IS NULL)
    )
);
-- 처리할 차례인 작업 찾기(pending·retry)
CREATE INDEX IF NOT EXISTS news_collection_jobs_ready_idx
    ON public.news_collection_jobs (source, next_attempt_at, first_seen_at)
    WHERE status IN ('pending', 'retry');
-- 임대 시간이 지난(중단된) 작업 회수
CREATE INDEX IF NOT EXISTS news_collection_jobs_lease_idx
    ON public.news_collection_jobs (source, lease_until) WHERE status = 'processing';
-- 끝난 작업 정리
CREATE INDEX IF NOT EXISTS news_collection_jobs_done_idx
    ON public.news_collection_jobs (finished_at) WHERE status = 'done';

-- 3. 수집 상태: naver·openrouter 요청 재개 시각과 최근 실행 보고서
CREATE TABLE IF NOT EXISTS public.news_collector_state (
    service TEXT PRIMARY KEY,
    blocked_until TIMESTAMPTZ,
    status_code INTEGER,
    reason TEXT,
    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

COMMENT ON TABLE public.news_collection_jobs IS
    '원본 식별자별 대기열·단계별 결과·재시도·작업 임대. 완료 시 본문/AI 중간 결과는 비워 중복 저장을 줄인다.';
COMMENT ON TABLE public.news_collector_state IS
    'naver/openrouter 요청 중단 시각과 collector의 최근 실행 보고서. JSONL/PVC를 사용하지 않는다.';
