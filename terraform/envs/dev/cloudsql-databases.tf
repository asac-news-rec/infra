# 같은 Cloud SQL 인스턴스(news-rec-pg) 안에서 서비스별로 데이터베이스를 분리한다(멘토 11/5, 11/15·16).
# - behavior_logs: 행동 로그 수집(logging_api)과 Airflow 내보내기 DAG(logging_airflow)가 쓴다.
# - airflow: Airflow 메타데이터. 지금은 GKE 안 PostgreSQL이고, 전환은 별도 작업이다.
# - mlflow: MLflow 기록 저장소. 전환은 별도 작업이다.
# DB 계정과 비밀번호는 Terraform으로 만들지 않는다(README-platform.md 참고).
# 모든 DB는 deletion_policy = "ABANDON"이다(아래 설명).

resource "google_sql_database" "behavior_logs" {
  project  = var.project_id
  instance = google_sql_database_instance.news.name
  name     = "behavior_logs"

  # 코드에서 이 리소스를 지우거나 이름을 바꿔도 실제 DB는 지우지 않는다(Terraform 관리에서만 빠짐).
  # 기본값 DELETE는 apply 한 번으로 DROP DATABASE가 되고, 되돌리려면 인스턴스 전체를 백업 시점으로 복원해야 한다(PR #53 리뷰).
  deletion_policy = "ABANDON"
}

resource "google_sql_database" "airflow" {
  project  = var.project_id
  instance = google_sql_database_instance.news.name
  name     = "airflow"

  # 코드에서 이 리소스를 지우거나 이름을 바꿔도 실제 DB는 지우지 않는다(Terraform 관리에서만 빠짐).
  # 기본값 DELETE는 apply 한 번으로 DROP DATABASE가 되고, 되돌리려면 인스턴스 전체를 백업 시점으로 복원해야 한다(PR #53 리뷰).
  deletion_policy = "ABANDON"
}

resource "google_sql_database" "mlflow" {
  project  = var.project_id
  instance = google_sql_database_instance.news.name
  name     = "mlflow"

  # 코드에서 이 리소스를 지우거나 이름을 바꿔도 실제 DB는 지우지 않는다(Terraform 관리에서만 빠짐).
  # 기본값 DELETE는 apply 한 번으로 DROP DATABASE가 되고, 되돌리려면 인스턴스 전체를 백업 시점으로 복원해야 한다(PR #53 리뷰).
  deletion_policy = "ABANDON"
}
