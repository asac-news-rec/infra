-- 네이버 수집기용 권한: 기존 앱 계정 news_app에 새 수집 표 권한 추가 (infra 이슈 #107, 요청: 백엔드 태원 님).
-- 수집기 DAG(collect_naver_news_postgres)는 기존 생성기와 같이 news_app 계정과 기존 Secret news-db-password를 쓴다(태원 님 12/7 답변).
-- 그래서 새 계정·새 Secret은 만들지 않고, V7에서 만든 표 권한만 더한다.
--
-- V7 적용 뒤에 실행한다(표가 없으면 GRANT가 실패하고 psql -1이라 전체가 취소된다).
-- 실행: postgres 계정(테이블 소유자).
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -v ON_ERROR_STOP=1 -1 -f V9__news_collector_grants.sql
-- 다시 실행해도 된다(GRANT는 이미 있는 권한이면 그대로 둔다).
--
-- 적용 전 확인: news_articles.id가 자동 번호(시퀀스)를 쓰면 INSERT에 시퀀스 사용 권한이 필요하다.
--   SELECT pg_get_serial_sequence('public.news_articles', 'id');
--   결과가 NULL이 아니면 그 시퀀스에 GRANT USAGE ON SEQUENCE <결과> TO news_app; 를 함께 실행한다.
--
-- 롤백(postgres로, psql -1). news_articles 권한은 백엔드 앱이 원래 쓰던 것이라 되돌리지 않는다:
--   REVOKE ALL ON public.news_collection_jobs, public.news_collector_state FROM news_app;

-- 태원 님이 #107에 준 003_grants.sql 그대로(계정은 news_app으로 확정). BEGIN/COMMIT은 psql -1이 대신한다.
GRANT USAGE ON SCHEMA public TO news_app;

-- 기사 표: 중복 확인용 조회, 수집한 기사 등록
GRANT SELECT, INSERT ON public.news_articles TO news_app;
-- 수집 대기열: 등록·임대(수정)·완료 정리(삭제)
GRANT SELECT, INSERT, UPDATE, DELETE ON public.news_collection_jobs TO news_app;
-- 수집 상태: 서비스별 재개 시각·보고서 기록
GRANT SELECT, INSERT, UPDATE ON public.news_collector_state TO news_app;
