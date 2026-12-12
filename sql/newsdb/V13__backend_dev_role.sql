-- 백엔드 개발용 기한부 DB 계정 (이슈 #125, 요청: 백엔드 태원 님 12/11 "주말 작업용 DB 편집 권한").
-- 관리자(postgres) 비밀번호를 나누어 주지 않고, 후보선정 표만 고칠 수 있는 계정을 따로 만든다.
--   news_candidate_owner (로그인 불가, 소유 그룹): V11의 새 표 5개와 앞으로 새로 만드는 표의 주인.
--   news_backend_dev     (로그인 가능, 12/18 23:59 KST 만료): 접속하면 자동으로 news_candidate_owner로 동작한다.
-- 할 수 있는 것: 새 표 5개 수정·인덱스(03 HNSW 포함)·삭제, 새 표 만들기, 기존 표 5개 읽기.
-- 못 하는 것: 기존 표(기사·조회·좋아요·좋아요 이력·반환 기록) 쓰기·구조 변경, 다른 계정 권한 변경.
-- 표를 소유 그룹이 갖게 한 이유: 로그인 계정을 12/18에 지워도 표가 함께 사라지거나 주인 없는 표가 남지 않는다.
--
-- 검증(12/12 로컬 PostgreSQL 16): Cloud SQL처럼 postgres를 슈퍼유저가 아닌 CREATEROLE 계정으로 두고 V10~V13 적용,
--   만료 정리(로그인 계정이 RESET ROLE로 직접 만든 표까지 그룹으로 옮겨짐), 전체 롤백까지 성공.
-- 실행: postgres 계정, V11 적용 뒤. 한 트랜잭션(-1)으로 실행한다. 비밀번호는 Secret Manager에서 읽어 변수로만 넘긴다(화면·파일에 남지 않음).
--   PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=newsdb user=postgres" -X -v ON_ERROR_STOP=1 -v dev_pw="$(gcloud secrets versions access latest --secret=news-db-backend-dev-password)" -1 -f V13__backend_dev_role.sql
--
-- 만료(12/18) 정리: 로그인 계정만 지운다. 소유 그룹과 표는 남는다(postgres로, psql -1로 한 번에).
-- Cloud SQL의 postgres는 슈퍼유저가 아니라서, 먼저 로그인 계정의 권한을 받아야 REASSIGN/DROP OWNED를 할 수 있다
-- (없으면 "Only roles with privileges of role news_backend_dev may reassign objects owned by it"로 멈춤, 12/12 로컬 재현).
-- postgres가 이 계정을 만들었으므로 ADMIN 권한이 있어 GRANT할 수 있다.
--   GRANT news_backend_dev TO postgres;
--   REASSIGN OWNED BY news_backend_dev TO news_candidate_owner;
--   DROP OWNED BY news_backend_dev;
--   DROP ROLE news_backend_dev;
--
-- 전체 롤백(표 주인을 postgres로 되돌리고 그룹까지 삭제, 데이터는 지우지 않음). postgres는 1번에서 그룹 구성원이 되어 바로 실행된다:
--   위 만료 정리를 먼저 한 뒤
--   REASSIGN OWNED BY news_candidate_owner TO postgres;
--   DROP OWNED BY news_candidate_owner;
--   DROP ROLE news_candidate_owner;

-- 0. 사전 점검: 비밀번호 변수가 비어 있으면 멈춘다. Secret이 없거나 값이 없으면 gcloud가 실패해도 psql은
--    빈 문자열을 받아 계속 진행하므로(12/12 실제 발생), 여기서 막는다. 값 자체는 출력하지 않는다.
SELECT set_config('newsrec.dev_pw_len', length(:'dev_pw')::text, true) IS NOT NULL AS dev_pw_checked;
DO $check$
BEGIN
    IF current_setting('newsrec.dev_pw_len')::int < 16 THEN
        RAISE EXCEPTION 'dev_pw가 비어 있거나 짧습니다. Secret news-db-backend-dev-password에 값을 먼저 넣으세요.';
    END IF;
END
$check$;

-- 1. 소유 그룹. postgres(Cloud SQL에서는 슈퍼유저가 아님)가 표 주인을 바꾸려면 이 그룹의 구성원이어야 한다.
CREATE ROLE news_candidate_owner NOLOGIN;
GRANT news_candidate_owner TO postgres;
GRANT USAGE, CREATE ON SCHEMA public TO news_candidate_owner;

-- 2. V11의 새 표 5개를 소유 그룹으로 옮긴다. 인덱스·제약도 함께 옮겨지고, news_app·news_readonly에 준 권한은 유지된다.
ALTER TABLE public.article_embeddings OWNER TO news_candidate_owner;
ALTER TABLE public.article_embedding_jobs OWNER TO news_candidate_owner;
ALTER TABLE public.reader_interest_versions OWNER TO news_candidate_owner;
ALTER TABLE public.article_exposures OWNER TO news_candidate_owner;
ALTER TABLE public.article_exposure_stats OWNER TO news_candidate_owner;

-- 3. 기존 표는 읽기만. 새 표에서 기사·반환 기록을 외래 키로 참조할 수 있게 키 열에만 REFERENCES를 준다.
GRANT SELECT ON public.news_articles, public.article_views, public.article_likes,
    public.article_like_history, public.news_impressions TO news_candidate_owner;
GRANT REFERENCES (id) ON public.news_articles TO news_candidate_owner;
GRANT REFERENCES (impression_id) ON public.news_impressions TO news_candidate_owner;

-- 4. 소유 그룹이 앞으로 만드는 표도 ML 조회 계정이 읽을 수 있게 한다(V2의 postgres 기본 권한과 같은 방식).
--    news_app 권한은 넓히지 않는다. 새 표를 앱이 써야 하면 소유 그룹이 그 표에만 직접 GRANT한다.
ALTER DEFAULT PRIVILEGES FOR ROLE news_candidate_owner IN SCHEMA public GRANT SELECT ON TABLES TO news_readonly;

-- 5. 로그인 계정. 만료 시각이 지나면 비밀번호 로그인이 거부된다. 동시 접속은 3개까지(max_connections 50 보호).
CREATE ROLE news_backend_dev LOGIN PASSWORD :'dev_pw'
    VALID UNTIL '2026-12-18 23:59:59+09' CONNECTION LIMIT 3
    IN ROLE news_candidate_owner;
GRANT CONNECT ON DATABASE newsdb TO news_backend_dev;
-- 접속하자마자 소유 그룹으로 동작하게 해서, 새로 만드는 표의 주인이 로그인 계정이 아니라 그룹이 되게 한다.
ALTER ROLE news_backend_dev SET role = 'news_candidate_owner';
