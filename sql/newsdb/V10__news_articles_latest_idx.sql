-- 최신순 피드 조회용 인덱스 2개 (infra 이슈 #121, 요청: 백엔드 태원 님).
-- backend app/repository.py의 피드 조회는 ORDER BY published_at DESC, id DESC LIMIT 21이다.
-- 지금은 정렬에 맞는 인덱스가 없어 news_articles 전체를 읽고(Seq Scan) 정렬한다(12/11 실측 15,993행, 19.197ms).
-- 정렬 순서와 같은 인덱스가 있으면 앞 21건만 읽고 멈출 수 있다.
--   ① 전체 최신순: (published_at DESC, id DESC)
--   ② 카테고리 최신순: (category, published_at DESC, id DESC) — WHERE category = ? 조건과 정렬을 함께 처리
--
-- 이름은 backend generate/load_postgres.py 45–49행과 같게 맞춘다(태원 님 12/11 확인).
-- IF NOT EXISTS는 이름만 비교하므로, 이름이 다르면 나중에 같은 열의 인덱스가 하나 더 생긴다.
--
-- CONCURRENTLY는 트랜잭션 블록 안에서 실행할 수 없으므로 psql -1을 붙이지 않는다(문장마다 자동 커밋).
-- CONCURRENTLY는 표를 잠그지 않아, 만드는 동안에도 기사 INSERT/UPDATE와 피드 조회가 계속 된다(대신 일반 인덱스보다 오래 걸린다).
-- 대신 시작 시점에 열려 있던 트랜잭션이 모두 끝날 때까지 기다린다. 오류 없이 오래 멈춰 있으면 기다리게 만드는 세션을 확인한다:
--   SELECT pid, state, xact_start, left(query, 80) FROM pg_stat_activity
--    WHERE datname = 'newsdb' AND xact_start IS NOT NULL ORDER BY xact_start;
-- 실행: postgres 계정(테이블 소유자), DB 이름은 newsdb(이슈 본문의 news_app은 계정 이름).
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -v ON_ERROR_STOP=1 -f V10__news_articles_latest_idx.sql
--
-- 확인(둘 다 indisvalid = t 이어야 한다):
--   SELECT indexrelid::regclass, indisvalid FROM pg_index
--    WHERE indexrelid IN ('public.news_articles_published_at_id_idx'::regclass,
--                         'public.news_articles_category_published_at_id_idx'::regclass);
--
-- 주의: CONCURRENTLY 생성이 중간에 실패하면(예: 연결 끊김) "INVALID" 인덱스가 남는다.
--       이때 이 파일을 다시 실행해도 IF NOT EXISTS 때문에 그냥 넘어가므로, 그 인덱스를 먼저 지우고 다시 실행한다(아래 롤백 문장).
--
-- 롤백(postgres로, psql -1 없이). 인덱스만 지우므로 데이터는 바뀌지 않고, 조회가 적용 전처럼 전체 탐색으로 돌아간다:
--   DROP INDEX CONCURRENTLY IF EXISTS public.news_articles_published_at_id_idx;
--   DROP INDEX CONCURRENTLY IF EXISTS public.news_articles_category_published_at_id_idx;

CREATE INDEX CONCURRENTLY IF NOT EXISTS news_articles_published_at_id_idx
    ON public.news_articles (published_at DESC, id DESC);

CREATE INDEX CONCURRENTLY IF NOT EXISTS news_articles_category_published_at_id_idx
    ON public.news_articles (category, published_at DESC, id DESC);
