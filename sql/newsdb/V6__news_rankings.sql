-- 인기순·좋아요순·급상승순 집계 결과 테이블과 집계 계정 (infra 이슈 #89, 요청: 백엔드 태원 님).
-- Airflow DAG가 5분마다 최근 24시간 인기순·좋아요순, 최근 5분 조회수 급상승순을 계산해 한 "버전"(snapshot_at)으로 저장한다.
-- API(FastAPI)는 저장된 버전을 읽고, 다음 페이지도 같은 버전을 써서 순위가 바뀌어도 중복·누락이 없게 한다.
-- 과거 버전은 DAG가 news_ranking_snapshots에서 지우면 news_rankings의 행이 함께 지워진다(ON DELETE CASCADE).
--
-- Flyway 버전 파일 형식. Flyway 도입 전이라(#61) 사람이 psql -1로 한 번 적용한다.
-- 실행: postgres 계정(테이블 소유자). 비밀번호는 psql 변수 ranker_pw로 넘긴다(이 파일에는 비밀번호가 없다).
-- 집계 계정은 gcloud sql users create로 만들면 cloudsqlsuperuser가 붙으므로 SQL로 만든다(V4와 같음).
-- 적용 전 조건: article_views(V5, PR #86)·article_likes(백엔드가 만든 표)가 먼저 있어야 한다. 없으면 GRANT가 실패하고 psql -1이라 전체가 취소된다.
--
-- 롤백(postgres로, psql -1, 데이터가 쌓이기 전에만):
--   REVOKE ALL ON public.news_ranking_snapshots, public.news_rankings FROM news_app;
--   DROP TABLE public.news_rankings, public.news_ranking_snapshots;
--   REVOKE ALL ON public.news_articles, public.article_views, public.article_likes FROM news_ranker;
--   REVOKE USAGE ON SCHEMA public FROM news_ranker; REVOKE CONNECT ON DATABASE newsdb FROM news_ranker;
--   DROP ROLE news_ranker;
-- Secret news-db-ranker-password는 news-ranking.tf에서 prevent_destroy를 먼저 빼야 destroy할 수 있다.

-- 1. 테이블 (태원 님이 #89에 준 SQL 그대로. BEGIN/COMMIT은 psql -1이 대신한다)
CREATE TABLE IF NOT EXISTS public.news_ranking_snapshots (
    snapshot_at TIMESTAMPTZ PRIMARY KEY,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS public.news_rankings (
    snapshot_at   TIMESTAMPTZ NOT NULL
        REFERENCES public.news_ranking_snapshots(snapshot_at)
        ON DELETE CASCADE,
    ranking_type  TEXT NOT NULL
        CHECK (ranking_type IN ('popular', 'likes', 'trending')),
    article_id    TEXT NOT NULL,
    rank_position BIGINT NOT NULL
        CHECK (rank_position > 0),
    score         BIGINT NOT NULL
        CHECK (score >= 0),
    PRIMARY KEY (snapshot_at, ranking_type, rank_position),
    UNIQUE (snapshot_at, ranking_type, article_id)
);

-- 2. Airflow 집계 계정. 목적별 계정 분리·최소 권한(11/19 멘토링). 쓰기 계정(news_app)은 쓰지 않는다.
CREATE ROLE news_ranker LOGIN PASSWORD :'ranker_pw';
GRANT CONNECT ON DATABASE newsdb TO news_ranker;
GRANT USAGE ON SCHEMA public TO news_ranker;

-- 집계 원천: 기사, 조회 기록, 좋아요 (조회만)
GRANT SELECT ON public.news_articles, public.article_views, public.article_likes TO news_ranker;
-- 결과: 조회·등록. 과거 버전 정리를 위해 snapshots만 삭제(rankings는 CASCADE로 함께 지워진다)
GRANT SELECT, INSERT ON public.news_ranking_snapshots, public.news_rankings TO news_ranker;
GRANT DELETE ON public.news_ranking_snapshots TO news_ranker;

-- 3. FastAPI 계정(Cloud Run news-feed의 PGUSER): 저장된 순위 조회만
GRANT SELECT ON public.news_ranking_snapshots, public.news_rankings TO news_app;
