-- [infra 머리말] 후보선정용 pgvector·신규 표 5개·news_impressions 컬럼 3개 (infra 이슈 #123의 2번, 요청: 백엔드 태원 님).
-- 아래 본문은 태원 님이 12/11 전달한 01_schema.sql 원문 그대로다(infra는 머리말과 맨 아래 롤백만 붙였다).
-- 실행: postgres 계정(테이블 소유자), 배스천 또는 WSL에서 Cloud SQL Auth Proxy(127.0.0.1:5433) 경유. 파일 안에 비밀번호는 없다.
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -X -v ON_ERROR_STOP=1 -f V11__candidate_schema.sql
-- 파일 안에 BEGIN/COMMIT이 있으므로 psql -1을 붙이지 않는다. 다음은 V12(인덱스)다.
-- 영향: 새 표 5개는 비어 있는 상태로 만든다. news_impressions의 새 컬럼 3개는 NULL 허용·기본값 없음이라
--   표를 다시 쓰지 않고(메타데이터만 변경) 기존 INSERT(app/repository.py, 컬럼 목록 지정)는 그대로 동작한다.
--   ALTER TABLE은 아주 짧게 표를 잠그며, lock_timeout 5s로 오래 기다리지 않고 실패한다(실패 시 전체 롤백).
-- 권한: news_app에 새 표 5개의 읽기·쓰기만 준다(DB 전체·앞으로 생길 표로 넓히지 않음).
--   조회 전용 news_readonly는 V2의 기본 권한(ALTER DEFAULT PRIVILEGES FOR ROLE postgres)으로 새 표를 자동 조회한다.

-- 후보선정 DB 구조. PostgreSQL 16 + pgvector 0.8.x 기준.
-- Infra 전달용 SQL이며 운영에는 아직 적용하지 않았습니다.
-- 실행: newsdb의 객체 생성/변경 권한이 있는 관리 계정으로
--   psql <접속옵션> -X -v ON_ERROR_STOP=1 -f 01_schema.sql
-- 자체 BEGIN/COMMIT 포함. 새 객체는 한 번만 생성하며 재실행 시 오류로 중단합니다.
-- 기존 앱 계정 news_app을 재사용합니다. 새 계정/비밀번호를 만들지 않습니다.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';
SET LOCAL search_path = pg_catalog, public;

DO $preflight$
BEGIN
    IF current_database() <> 'newsdb' THEN
        RAISE EXCEPTION 'newsdb에 접속해서 실행해야 합니다. 현재 DB: %', current_database();
    END IF;
    IF to_regclass('public.news_articles') IS NULL
       OR to_regclass('public.article_views') IS NULL
       OR to_regclass('public.article_likes') IS NULL
       OR to_regclass('public.news_impressions') IS NULL THEN
        RAISE EXCEPTION '기존 기사/조회/좋아요/반환 테이블이 먼저 필요합니다.';
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'news_app') THEN
        RAISE EXCEPTION '기존 news_app 역할이 없습니다.';
    END IF;
END
$preflight$;

-- 1. pgvector: 기존 public 스키마에 확장 추가. public 자체를 새로 만들지 않습니다.
CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;

DO $extension_schema$
BEGIN
    IF NOT EXISTS (
        SELECT FROM pg_extension e
        JOIN pg_namespace n ON n.oid = e.extnamespace
        WHERE e.extname = 'vector' AND n.nspname = 'public'
    ) THEN
        RAISE EXCEPTION 'vector 확장이 public에 설치되어 있어야 합니다.';
    END IF;
END
$extension_schema$;

-- 2. 신규 표: 기사별 E5 벡터. 여러 임베딩 버전을 공존시킬 수 있습니다.
-- embedding_version은 모델 revision + 입력 규칙을 식별하는 앱 설정값입니다.
-- 예: e5-base-<고정commit>-title-summary-v1. 서로 다른 버전끼리 비교하지 않습니다.
CREATE TABLE public.article_embeddings (
    article_id TEXT NOT NULL REFERENCES public.news_articles(id) ON DELETE CASCADE,
    embedding_version TEXT NOT NULL CHECK (btrim(embedding_version) <> ''),
    model_name TEXT NOT NULL CHECK (btrim(model_name) <> ''),
    model_revision TEXT NOT NULL CHECK (model_revision ~ '^[0-9a-f]{40}$'),
    input_version TEXT NOT NULL CHECK (btrim(input_version) <> ''),
    content_hash TEXT NOT NULL CHECK (content_hash ~ '^[0-9a-f]{64}$'),
    embedding public.vector(768) NOT NULL,
    generated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (article_id, embedding_version),
    -- 0벡터를 거부하고 E5 출력의 정규화를 검증합니다.
    CONSTRAINT article_embeddings_unit_norm_ck
        CHECK (public.vector_norm(embedding) BETWEEN 0.999 AND 1.001)
);

-- 활성 임베딩 버전의 벡터를 기사와 결합해서 검색할 때 사용합니다.
-- 이 B-tree는 벡터의 거리 계산을 가속하는 ANN 인덱스가 아닙니다.
CREATE INDEX article_embeddings_version_article_idx
    ON public.article_embeddings (embedding_version, article_id);

-- 3. 신규 표: 상시 실행하는 임베딩 프로그램의 작업/재시도 상태.
-- job_id와 lease_token은 앱에서 UUID를 생성합니다(Python 3.14의 uuid7 사용 가능).
-- 기사 저장과 작업 INSERT는 앱에서 같은 트랜잭션으로 처리해야 합니다.
CREATE TABLE public.article_embedding_jobs (
    job_id UUID PRIMARY KEY,
    article_id TEXT NOT NULL REFERENCES public.news_articles(id) ON DELETE CASCADE,
    embedding_version TEXT NOT NULL CHECK (btrim(embedding_version) <> ''),
    model_name TEXT NOT NULL CHECK (btrim(model_name) <> ''),
    model_revision TEXT NOT NULL CHECK (model_revision ~ '^[0-9a-f]{40}$'),
    input_version TEXT NOT NULL CHECK (btrim(input_version) <> ''),
    content_hash TEXT NOT NULL CHECK (content_hash ~ '^[0-9a-f]{64}$'),
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'retry', 'processing', 'done', 'dead', 'superseded')),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    max_attempts INTEGER NOT NULL DEFAULT 8 CHECK (max_attempts > 0),
    next_attempt_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    lease_token UUID,
    lease_until TIMESTAMPTZ,
    last_error TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    finished_at TIMESTAMPTZ,
    UNIQUE (article_id, embedding_version, content_hash),
    CHECK (attempts <= max_attempts),
    CONSTRAINT article_embedding_jobs_lease_ck CHECK (
        (status = 'processing' AND lease_token IS NOT NULL AND lease_until IS NOT NULL)
        OR (status <> 'processing' AND lease_token IS NULL AND lease_until IS NULL)
    ),
    CONSTRAINT article_embedding_jobs_finished_ck CHECK (
        (status IN ('done', 'dead', 'superseded') AND finished_at IS NOT NULL)
        OR (status IN ('pending', 'retry', 'processing') AND finished_at IS NULL)
    )
);

-- 순서대로 처리할 대기 작업, 멈춘 프로그램의 임대 만료 작업, 종료 작업 정리.
CREATE INDEX article_embedding_jobs_ready_idx
    ON public.article_embedding_jobs (next_attempt_at, created_at, job_id)
    WHERE status IN ('pending', 'retry');
CREATE INDEX article_embedding_jobs_lease_idx
    ON public.article_embedding_jobs (lease_until, job_id)
    WHERE status = 'processing';
CREATE INDEX article_embedding_jobs_finished_idx
    ON public.article_embedding_jobs (finished_at)
    WHERE status IN ('done', 'dead', 'superseded');

-- 4. 신규 표: 사용자 관심 캐시를 갱신할 때 비교하는 숫자.
-- 프로필 벡터/next/페이지는 이 표에 저장하지 않고 Valkey에 저장합니다.
-- 행동 저장 시 앱이 같은 트랜잭션에서 version을 증가시켜야 합니다(트리거 없음).
CREATE TABLE public.reader_interest_versions (
    reader_id TEXT PRIMARY KEY CHECK (btrim(reader_id) <> ''),
    version BIGINT NOT NULL DEFAULT 1 CHECK (version > 0),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

-- 5. 신규 표: 실제 화면 노출의 온라인 사본. API 반환만으로 INSERT하지 않습니다.
-- impression별 한 행으로 재전송/화면 재진입 시 노출 기회 중복 집계를 방지합니다.
-- article_id/reader_id는 news_impressions에서 결합하므로 중복 저장하지 않습니다.
CREATE TABLE public.article_exposures (
    impression_id UUID PRIMARY KEY
        REFERENCES public.news_impressions(impression_id) ON DELETE CASCADE,
    first_event_id UUID NOT NULL UNIQUE,
    exposed_at TIMESTAMPTZ NOT NULL CHECK (isfinite(exposed_at)),
    received_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    measurement_version TEXT NOT NULL CHECK (btrim(measurement_version) <> ''),
    source TEXT NOT NULL CHECK (source IN ('browser', 'simulator'))
);

-- 실제 브라우저의 최근 시간창 집계. PK가 impression 중복을 막으므로 COUNT(*) 가능.
CREATE INDEX article_exposures_browser_time_idx
    ON public.article_exposures (exposed_at, impression_id)
    WHERE source = 'browser';

-- 6. 신규 표: 최근 24시간 등 하나의 활성 시간창에 대한 기사별 노출 수.
-- 기사별 1행. 원본 노출/과거 평가 기록은 article_exposures·기존 로그에 남습니다.
-- 집계 프로그램은 같은 트랜잭션에서 전체 활성 집합을 교체/갱신하고 잔여 행을 정리합니다.
-- 노출 0인 대상 기사도 0으로 넣습니다. 누락 행과 0회는 다릅니다.
CREATE TABLE public.article_exposure_stats (
    article_id TEXT PRIMARY KEY REFERENCES public.news_articles(id) ON DELETE CASCADE,
    exposure_count BIGINT NOT NULL CHECK (exposure_count >= 0),
    window_start TIMESTAMPTZ NOT NULL CHECK (isfinite(window_start)),
    window_end TIMESTAMPTZ NOT NULL CHECK (isfinite(window_end)),
    measurement_version TEXT NOT NULL CHECK (btrim(measurement_version) <> ''),
    computed_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CHECK (window_start < window_end)
);

-- 저노출 후보 집합을 작은 노출 수부터 찾기. 기사 발행 시각은 원본 기사와 결합합니다.
CREATE INDEX article_exposure_stats_count_idx
    ON public.article_exposure_stats (exposure_count, article_id);

-- 7. 기존 표 변경: 컬럼 3개 추가. 기존 행과 기존 INSERT 코드는 NULL로 호환됩니다.
ALTER TABLE public.news_impressions
    ADD COLUMN feed_session_id UUID,
    ADD COLUMN page_no INTEGER,
    ADD COLUMN candidate_context JSONB;

-- 새 후보 피드만 세 항목을 함께 기록합니다. 대용량 기존 표 검사는 02에서 수행합니다.
ALTER TABLE public.news_impressions
    ADD CONSTRAINT news_impressions_candidate_context_ck CHECK (
        (feed_session_id IS NULL AND page_no IS NULL AND candidate_context IS NULL)
        OR (
            feed_session_id IS NOT NULL
            AND page_no IS NOT NULL AND page_no > 0
            AND candidate_context IS NOT NULL
            AND jsonb_typeof(candidate_context) = 'object'
        )
    ) NOT VALID;

COMMENT ON TABLE public.article_embeddings IS
    'E5 콘텐츠 벡터. 후보모델 학습 가중치가 아니며 모델/입력 버전별로 분리.';
COMMENT ON TABLE public.article_embedding_jobs IS
    '기사 저장 후 상시 프로그램이 처리하는 작업 상태. 시간 단위 배치/스케줄러가 아님.';
COMMENT ON TABLE public.reader_interest_versions IS
    'DB 행동 버전과 Valkey 프로필 버전을 비교. 행동 저장 코드의 원자적 증가 필요.';
COMMENT ON TABLE public.article_exposures IS
    '화면 노출의 온라인 사본. 구간별 원본 이벤트는 기존 로깅에 보존.';
COMMENT ON TABLE public.article_exposure_stats IS
    '최근 시간창의 브라우저 노출 집계. 집계 신선도와 전달 지연은 별도 관측.';
COMMENT ON COLUMN public.news_impressions.feed_session_id IS 'Valkey 피드 세션 UUID. 세션 상태 자체는 Valkey에 저장.';
COMMENT ON COLUMN public.news_impressions.page_no IS '같은 피드 세션에서 1부터 시작하는 페이지 번호.';
COMMENT ON COLUMN public.news_impressions.candidate_context IS
    'candidate_sources, selected_source, embedding_version, profile/policy_version, 행동 버전, 집계 시각, 소스 점수/순위 등. pCTR score와 구분.';

-- 8. 기존 앱 계정 재사용. E5 프로그램도 같은 DB 계정을 사용하는 초기 범위입니다.
-- 권한을 DB 전체/앞으로 생길 모든 표로 확대하지 않습니다. UUID 사용으로 시퀀스 불필요.
GRANT USAGE ON SCHEMA public TO news_app;
GRANT SELECT ON public.news_articles, public.article_views, public.article_likes,
    public.article_like_history, public.news_impressions TO news_app;
GRANT INSERT ON public.news_impressions TO news_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.article_embeddings,
    public.article_embedding_jobs, public.article_exposure_stats TO news_app;
GRANT SELECT, INSERT, UPDATE ON public.reader_interest_versions TO news_app;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.article_exposures TO news_app;

COMMIT;

-- 적용 확인: SELECT extversion FROM pg_extension WHERE extname = 'vector';
-- 다음: 02_indexes.sql을 -1/BEGIN 없이 실행. 03_vector_index_optional.sql은 선택 사항.
-- 롤백: 앱을 이전 경로로 전환한 뒤 담당자가 새 데이터 보존 여부를 확인해서 별도 수행.
-- 공유 vector 확장을 CASCADE로 제거하지 않습니다. 이 파일은 데이터를 삭제하지 않습니다.

-- [infra 롤백] V12 롤백을 먼저 한 뒤, 새 표의 데이터를 버려도 되는지 태원 님 확인 후 postgres로 실행한다(데이터 삭제됨).
--   BEGIN;
--   ALTER TABLE public.news_impressions DROP CONSTRAINT IF EXISTS news_impressions_candidate_context_ck;
--   ALTER TABLE public.news_impressions DROP COLUMN IF EXISTS candidate_context, DROP COLUMN IF EXISTS page_no, DROP COLUMN IF EXISTS feed_session_id;
--   DROP TABLE IF EXISTS public.article_exposure_stats, public.article_exposures, public.reader_interest_versions,
--       public.article_embedding_jobs, public.article_embeddings;
--   COMMIT;
--   -- vector 확장은 다른 표가 쓰지 않을 때만 CASCADE 없이: DROP EXTENSION IF EXISTS vector;
--
-- [infra 롤백: 기존 표 권한] 8번은 기존 표 5개에 SELECT를 줍니다. 이 중 V11 전부터 있던 권한은 남기고 새로 생긴 것만 회수합니다.
--   적용 전에 아래 결과를 PR 댓글에 남겨 둔다(news_app이 이미 가진 권한 목록):
--     SELECT table_name, string_agg(privilege_type, ',' ORDER BY privilege_type) FROM information_schema.role_table_grants
--     WHERE grantee = 'news_app' AND table_name IN ('news_articles','article_views','article_likes','article_like_history','news_impressions')
--     GROUP BY table_name ORDER BY table_name;
--   롤백 때는 그 목록에 SELECT가 없던 표만 회수한다. 예: news_impressions가 INSERT만 있었다면
--     REVOKE SELECT ON public.news_impressions FROM news_app;   -- INSERT는 기존 권한이라 유지
