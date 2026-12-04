-- 기사 상세 조회 기록 테이블 (infra 이슈 #85, 요청: 백엔드 태원 님).
-- 기사 상세를 한 번 볼 때마다 1행을 남기고, 최근 24시간 조회수로 인기 기사를 고른다.
-- 기사가 지워져도 조회 기록을 남기려고 article_id에 외래 키를 걸지 않는다.
-- view_id는 기본값이 없어 백엔드가 UUID를 만들어 넣는다.
-- 보관 기간: 3일(태원 님, 11/30). 3일 지난 행을 지우는 정리 작업은 후속으로 붙인다(이 파일에는 없음).
-- 새로고침 중복은 저장은 그대로 하고, 집계할 때 reader_id 기준으로 거르는 방식을 백엔드가 검토 중.
--
-- Flyway 버전 파일 형식. Flyway 도입 전이라(#61) 사람이 psql -1로 한 번 적용한다.
-- 실행: postgres 계정(테이블 소유자).

CREATE TABLE IF NOT EXISTS public.article_views (
    view_id    UUID PRIMARY KEY,
    reader_id  TEXT NOT NULL,
    article_id TEXT NOT NULL,
    viewed_at  TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 최근 24시간 조회수 집계용: viewed_at 범위로 먼저 좁힌 뒤 article_id로 묶는다.
CREATE INDEX IF NOT EXISTS article_views_viewed_at_article_id_idx
    ON public.article_views (viewed_at, article_id);

-- 백엔드 FastAPI의 DB 계정(Cloud Run news-feed의 PGUSER)에 저장(INSERT)과 집계 조회(SELECT).
GRANT SELECT, INSERT ON public.article_views TO news_app;
