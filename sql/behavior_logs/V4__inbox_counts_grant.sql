-- 로깅 병목 2차 개선(frontend PR #73, 커밋 c539a07, 이슈 #72) 운영 반영 (infra 이슈 #91).
-- 새 표 inbox_counts는 served_records·action_records에 줄이 들어오거나 지워질 때 트리거가 건수를 고친다.
-- Airflow 내보내기 DAG가 오래된 로그를 지우면(prune) 그 트리거가 logging_airflow 권한으로 돌아 이 표를 고치므로 SELECT·UPDATE가 필요하다.
-- 원본: frontend services/logging-server/sql/airflow-grants.sql 마지막 GRANT.
-- 실행: logging_api(표 소유자), psql. 2026-12-01 11:21 KST 적용, has_table_privilege SELECT t / UPDATE t.
GRANT SELECT, UPDATE ON behavior_logging.inbox_counts TO logging_airflow;
