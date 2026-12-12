-- [infra 머리말] 후보선정용 기존 표 인덱스 (infra 이슈 #123의 2번, 요청: 백엔드 태원 님). V11 다음에 실행한다.
-- 아래 본문은 태원 님이 12/11 전달한 02_indexes.sql 원문 그대로다(infra는 머리말과 맨 아래 롤백만 붙였다).
-- 실행: postgres 계정, Cloud SQL Auth Proxy(127.0.0.1:5433) 경유. CONCURRENTLY라서 psql -1을 붙이지 않는다.
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -X -v ON_ERROR_STOP=1 -f V12__candidate_indexes.sql
-- 1·2번 인덱스는 V10(12/12 적용)과 이름·정의가 같아 IF NOT EXISTS로 건너뛴다.
-- CONCURRENTLY는 시작 시점에 열려 있던 트랜잭션이 끝날 때까지 기다린다. 오래 멈춰 있으면 V10 머리말의 pg_stat_activity 쿼리로 확인한다.
-- 결과 확인은 sql/newsdb/checks/candidate_verify.sql(읽기 전용)로 한다.

-- 기존 표의 온라인 인덱스 추가. 01_schema.sql 뒤에 실행합니다.
-- 실행: psql <접속옵션> -X -v ON_ERROR_STOP=1 -f 02_indexes.sql
-- 중요: CONCURRENTLY 때문에 -1/--single-transaction 또는 BEGIN으로 감싸지 않습니다.
-- 각 문장은 별도 적용됩니다. 중간 실패 시 성공한 인덱스는 유지됩니다.
-- 같은 이름의 인덱스가 있으면 정의/유효성 확인 후 실행합니다(아래 SELECT 참고).

SET lock_timeout = '5s';
SET statement_timeout = '10min';

DO $preflight$
BEGIN
    IF current_database() <> 'newsdb'
       OR to_regclass('public.article_embeddings') IS NULL THEN
        RAISE EXCEPTION 'newsdb에서 01_schema.sql 적용 후 실행해야 합니다.';
    END IF;
    IF EXISTS (
        SELECT FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND NOT i.indisvalid
          AND c.relname IN (
              'news_articles_published_at_id_idx',
              'news_articles_category_published_at_id_idx',
              'article_views_reader_time_idx',
              'article_likes_reader_time_idx',
              'news_impressions_feed_position_uidx',
              'news_impressions_feed_article_uidx'
          )
    ) THEN
        RAISE EXCEPTION '동명 INVALID 인덱스를 먼저 점검해야 합니다. IF NOT EXISTS로 복구되지 않습니다.';
    END IF;
END
$preflight$;

-- 1. 전체 최신 후보. 기존 적재 코드에서도 동일 이름/정의를 사용하므로 중복 생성 방지.
CREATE INDEX CONCURRENTLY IF NOT EXISTS news_articles_published_at_id_idx
    ON public.news_articles (published_at DESC, id DESC);

-- 2. 카테고리 필터가 있는 최신 후보.
CREATE INDEX CONCURRENTLY IF NOT EXISTS news_articles_category_published_at_id_idx
    ON public.news_articles (category, published_at DESC, id DESC);

-- 3. 한 독자의 최근 열람/읽음 제외 집합을 읽기. 기존 (viewed_at, article_id)는 유지.
CREATE INDEX CONCURRENTLY IF NOT EXISTS article_views_reader_time_idx
    ON public.article_views (reader_id, viewed_at DESC, view_id DESC)
    INCLUDE (article_id);

-- 4. 한 독자의 현재 좋아요 중 최근 N개를 읽기. 기존 PK(reader_id, article_id)는 유지.
CREATE INDEX CONCURRENTLY IF NOT EXISTS article_likes_reader_time_idx
    ON public.article_likes (reader_id, liked_at DESC, article_id);

-- 5. 같은 세션/페이지/위치에 서로 다른 반환을 저장하지 못하게 하는 DB 보조 장치.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS news_impressions_feed_position_uidx
    ON public.news_impressions (feed_session_id, page_no, position)
    WHERE feed_session_id IS NOT NULL;

-- 6. 같은 세션에서 같은 기사 재반환 방지. 새 세션에서는 같은 기사를 가질 수 있습니다.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS news_impressions_feed_article_uidx
    ON public.news_impressions (feed_session_id, article_id)
    WHERE feed_session_id IS NOT NULL;

-- 이전 행은 새 컬럼이 모두 NULL이므로 기존 방식과 호환됩니다.
ALTER TABLE public.news_impressions
    VALIDATE CONSTRAINT news_impressions_candidate_context_ck;

SELECT t.relname AS table_name, c.relname AS index_name,
       i.indisvalid, pg_get_indexdef(i.indexrelid) AS definition
FROM pg_index i
JOIN pg_class c ON c.oid = i.indexrelid
JOIN pg_class t ON t.oid = i.indrelid
JOIN pg_namespace n ON n.oid = t.relnamespace
WHERE n.nspname = 'public'
  AND t.relname IN ('news_articles', 'article_views', 'article_likes', 'news_impressions',
                   'article_embeddings', 'article_embedding_jobs',
                   'reader_interest_versions', 'article_exposures', 'article_exposure_stats')
ORDER BY t.relname, c.relname;

-- [infra 롤백] 이 파일이 새로 만든 인덱스 4개만 지운다(postgres로, psql -1 없이). 1·2번은 V10 소유라 지우지 않는다.
--   DROP INDEX CONCURRENTLY IF EXISTS public.news_impressions_feed_article_uidx;
--   DROP INDEX CONCURRENTLY IF EXISTS public.news_impressions_feed_position_uidx;
--   DROP INDEX CONCURRENTLY IF EXISTS public.article_likes_reader_time_idx;
--   DROP INDEX CONCURRENTLY IF EXISTS public.article_views_reader_time_idx;
