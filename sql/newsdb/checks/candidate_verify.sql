-- [infra 머리말] V11·V12 적용 결과 확인(읽기 전용, infra 이슈 #123의 2번). 태원 님이 12/11 전달한 04_verify.sql 원문 그대로다.
-- 실행: PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -X -v ON_ERROR_STOP=1 -f sql/newsdb/checks/candidate_verify.sql
-- V번호가 없는 이유: DB를 바꾸지 않는 확인용이라 적용 순서에 들어가지 않는다.

-- 적용 결과 읽기 전용 확인. 벡터 생성/작업 등록/프로필 갱신 프로그램은 별도 구현입니다.
BEGIN READ ONLY;
SET LOCAL statement_timeout = '10s';

SELECT current_database(), current_user;
SELECT extname, extversion FROM pg_extension WHERE extname = 'vector';

SELECT table_name, column_name, data_type, udt_name, is_nullable
FROM information_schema.columns
WHERE table_schema = 'public'
  AND (table_name IN ('article_embeddings', 'article_embedding_jobs',
                     'reader_interest_versions', 'article_exposures', 'article_exposure_stats')
       OR (table_name = 'news_impressions'
           AND column_name IN ('feed_session_id', 'page_no', 'candidate_context')))
ORDER BY table_name, ordinal_position;

SELECT c.relname AS index_name, i.indisvalid, pg_get_indexdef(i.indexrelid) AS definition
FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public'
  AND (c.relname LIKE 'article_embedding%'
       OR c.relname LIKE 'article_exposure%'
       OR c.relname LIKE 'news_impressions_feed_%'
       OR c.relname IN ('article_views_reader_time_idx', 'article_likes_reader_time_idx',
                       'news_articles_published_at_id_idx',
                       'news_articles_category_published_at_id_idx'))
ORDER BY c.relname;

SELECT table_name, privilege_type
FROM information_schema.table_privileges
WHERE table_schema = 'public' AND grantee = 'news_app'
  AND table_name IN ('article_embeddings', 'article_embedding_jobs',
                     'reader_interest_versions', 'article_exposures', 'article_exposure_stats')
ORDER BY table_name, privilege_type;

COMMIT;
