# behavior_logs 권한 변경 기록

Cloud SQL `news-rec-pg`의 데이터베이스 `behavior_logs`(로깅 DB)에 사람이 적용한 SQL입니다. 스키마 `behavior_logging`과 테이블은 로깅 API(`logging_api`)가 기동할 때 직접 만들고 `schema_version`으로 관리합니다. 여기에는 그 위에 얹는 권한만 둡니다.
파일 이름은 Flyway 버전 형식(`V<버전>__<설명>.sql`)입니다. Flyway 도입(이슈 #61) 때 옮기고, 이미 적용된 버전은 baseline으로 처리합니다.

| 버전 | 내용 | 이슈 | 적용 |
| --- | --- | --- | --- |
| V1 | `logging_airflow`에 내보내기용 권한(원본: frontend `8bacd79` `airflow-grants.sql`) | #58 | 2026-11-23 14:41 KST, 장주현 (logging_api 계정, psql -1) |
| V2 | 대조용 조회 계정 `logging_readonly` 생성, `behavior_logs` 접속. 비밀번호는 Secret `logging-db-readonly-password`(세호 님 계정에 읽기 권한) | 세호 님 요청(11/25) | 2026-11-25 14:15 KST, 장주현 (postgres 계정, psql -1) |
| V3 | `logging_readonly`에 `behavior_logging` 사용과 표 4개(served_records, action_records, export_jobs, export_members) SELECT | 세호 님 요청(11/25) | 2026-11-25 14:15 KST, 장주현 (logging_api 계정, psql -1) |
| V4 | `logging_airflow`에 `inbox_counts`(로그 건수 장부) SELECT·UPDATE. 로깅 2차 개선(frontend #73)의 트리거 때문에 prune에 필요 | #91 | 2026-12-01 11:21 KST, 장주현 (logging_api 계정) |
| (V4 무효) | 세호 님 스키마 v2 전환(frontend #81 `5aaeeca`)으로 `inbox_counts` 표·트리거가 삭제되어 V4 권한도 함께 사라짐. 우리가 실행한 SQL 없음. **V4를 다시 적용하지 않는다**(표가 없어 실패) | #97 | 2026-12-02 확인 |
| V5 | `logging_airflow`에 served_records·action_records의 `canonical_json` 열 UPDATE(열 단위). 로깅 정리(frontend #98 `3fe3ee7`)에서 GCS에 올린 기록의 원본 JSON을 비우는 데 필요 | #129 | 2026-12-14 09:48:58 KST 재적용, 장주현 (logging_api 계정). 09:46:20 첫 적용 뒤 09:46:26 REVOKE를 잘못 실행해 다시 적용, 09:49:02 확인 t/t |

## 적용 방법 (WSL)

1. 터미널 A: `cloud-sql-proxy final-project-513508:asia-northeast3:news-rec-pg --port 5433`
2. 터미널 B(저장소 루트): **소유자 `logging_api`** 계정으로 실행한다. 비밀번호는 Secret `logging-api-db-password`에서 읽어 환경 변수로만 넘긴다.
   `psql "host=127.0.0.1 port=5433 dbname=behavior_logs user=logging_api" -v ON_ERROR_STOP=1 -1 -f sql/behavior_logs/V1__airflow_grants.sql`
3. `postgres`로 실행하면 테이블 권한이 경고만 남기고 적용되지 않는다(소유자가 아니므로). 적용 후 `has_table_privilege`로 확인한다.

## 되돌리기

V5 되돌리기(순서 중요): 권한을 먼저 빼면 새 Airflow 이미지(`3fe3ee7`)의 정리 단계가 권한 오류로 실패합니다.
1. Airflow 이미지를 `3.2.2-logging-5aaeeca`로 되돌립니다(`helm/airflow/README.md`의 12/14 항목, 서명 키 주의 포함).
2. `logging_api`로 `REVOKE UPDATE (canonical_json) ON behavior_logging.served_records, behavior_logging.action_records FROM logging_airflow;`
3. 확인: `has_column_privilege(... 'canonical_json', 'UPDATE')`가 f/f.
- 이미 비운 `canonical_json` 값은 되돌아오지 않습니다. 원본은 GCS raw-logs 버킷에 있고, 12/14 표본 30건이 DB 기록의 SHA-256과 일치함을 세호 님이 확인했습니다.
- 주의: 적용 명령과 되돌리기 명령을 한 번에 붙여 넣지 않습니다(12/14 실제로 함께 실행돼 다시 적용함).

V4 되돌리기: 12/2 스키마 v2 전환으로 `inbox_counts`가 없어져 되돌릴 것이 없습니다(#97).

V1 되돌리기는 두 계정으로 나눠 실행합니다(PR #68 리뷰).
1. `logging_api`(스키마·표 소유자): `REVOKE ALL ON ALL TABLES IN SCHEMA behavior_logging FROM logging_airflow; REVOKE USAGE ON SCHEMA behavior_logging FROM logging_airflow;`
2. `postgres`(DB 접속 권한): `REVOKE CONNECT ON DATABASE behavior_logs FROM logging_airflow;`

V1은 위 표대로 11/23 14:41에 이미 적용했습니다. 남은 일은 Airflow 내보내기 실행 확인이었고, 11/25부터 5분마다 자동 실행 중입니다(12/1 확인).

V2·V3 적용(WSL, 터미널 A의 proxy를 켠 채로):
1. `PGPASSWORD="$(gcloud secrets versions access latest --secret=news-db-admin-password)" psql "host=127.0.0.1 port=5433 dbname=behavior_logs user=postgres" -v ON_ERROR_STOP=1 -v ro_pw="$(gcloud secrets versions access latest --secret=logging-db-readonly-password)" -1 -f sql/behavior_logs/V2__logging_readonly_role.sql`
2. `PGPASSWORD="$(gcloud secrets versions access latest --secret=logging-api-db-password)" psql "host=127.0.0.1 port=5433 dbname=behavior_logs user=logging_api" -v ON_ERROR_STOP=1 -1 -f sql/behavior_logs/V3__logging_readonly_grants.sql`
3. 확인: `logging_readonly`로 접속해 표 4개 count와 `has_table_privilege('behavior_logging.served_records','DELETE')` = f. 11/25 결과 served 260, actions 121, jobs 4, members 133, f.
- raw-logs 버킷 읽기는 세호 님 계정에 `gcloud storage buckets add-iam-policy-binding … --role=roles/storage.objectViewer --condition=None`으로 줬습니다(버킷에 조건부 권한이 있어 `--condition=None` 필요). Terraform 밖 변경입니다.

V2·V3 되돌리기: `logging_api`로 `REVOKE SELECT ON ALL TABLES IN SCHEMA behavior_logging FROM logging_readonly; REVOKE USAGE ON SCHEMA behavior_logging FROM logging_readonly;` → `postgres`로 `REVOKE CONNECT ON DATABASE behavior_logs FROM logging_readonly; DROP ROLE logging_readonly;` → Secret `logging-db-readonly-password` 삭제, 버킷 권한 `remove-iam-policy-binding`.
