-- 네이버 원본 기사 중복 저장 방지 UNIQUE 인덱스 (infra 이슈 #107, 요청: 백엔드 태원 님).
-- 같은 (출처, 언론사 ID, 원본 기사 ID)의 기사가 news_articles에 두 번 들어가지 않게 한다.
-- 기존 기사는 세 칸이 모두 NULL인데, PostgreSQL은 NULL끼리를 같은 값으로 보지 않으므로 인덱스 생성이 막히지 않는다.
--
-- V7 적용 뒤에 실행한다. CONCURRENTLY는 트랜잭션 블록 안에서 실행할 수 없으므로 psql -1을 붙이지 않는다(자동 커밋).
-- CONCURRENTLY는 표를 잠그지 않아, 만드는 동안에도 기존 뉴스의 INSERT/UPDATE가 계속 된다(대신 일반 인덱스보다 오래 걸린다).
-- 실행: postgres 계정(테이블 소유자).
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -v ON_ERROR_STOP=1 -f V8__news_articles_source_uidx.sql
--
-- 주의: CONCURRENTLY 생성이 중간에 실패하면(예: 중복 값, 연결 끊김) "INVALID" 인덱스가 남는다.
--       이때 이 파일을 다시 실행해도 IF NOT EXISTS 때문에 그냥 넘어가므로, 먼저 지우고 다시 실행한다:
--   확인: SELECT indexrelid::regclass, indisvalid FROM pg_index WHERE indexrelid = 'public.news_articles_source_identity_uidx'::regclass;
--   지우기: DROP INDEX CONCURRENTLY IF EXISTS public.news_articles_source_identity_uidx;
--
-- 수집 DAG(collect_naver_news_postgres)는 V7 → V8(위 확인 쿼리에서 indisvalid = t) → V9까지 끝난 뒤에만 켠다.
-- 수집기의 기사 INSERT가 ON CONFLICT (source, source_publisher_id, source_article_id)를 쓰므로, 이 인덱스가 없으면 INSERT가 오류로 실패한다.
--
-- 롤백(postgres로, psql -1 없이): DROP INDEX CONCURRENTLY IF EXISTS public.news_articles_source_identity_uidx;

-- 태원 님이 #107에 준 002_source_index.sql 그대로.
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS news_articles_source_identity_uidx
    ON public.news_articles (source, source_publisher_id, source_article_id);
