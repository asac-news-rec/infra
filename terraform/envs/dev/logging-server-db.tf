# 로깅 서버(Cloud Run)가 Cloud SQL의 behavior_logs DB에 접속하기 위한 권한(이슈 #52).
# Cloud Run은 내장 Auth Proxy(Unix 소켓)로 접속하므로 서비스 계정에 Cloud SQL Client 역할이 필요하다.
# DB 접속 문자열(비밀번호 포함)은 Secret Manager의 logging-api-database-url에 있다.
# Secret 껍데기는 Terraform이 만들고, 값(버전)은 사람이 gcloud로 넣는다. 그래서 값은 코드와 state에 남지 않는다(PR #53 리뷰).
# 11/17~18 gcloud로 먼저 만든 Secret 3개는 terraform import로 가져왔다(README-platform.md "DB 사용자 만들기").

# 범위: 프로젝트 수준이라 이 프로젝트의 모든 Cloud SQL 인스턴스에 접속 자격이 생긴다. 지금 인스턴스는 news-rec-pg 하나뿐이다.
# 인스턴스를 하나라도 추가하면 이 바인딩을 다시 검토한다(인스턴스 한정 IAM Condition으로 바꾸기). Cloud SQL은 인스턴스 단위 IAM이 없다.
resource "google_project_iam_member" "logging_server_cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.logging_server.email}"
}

# 접속 문자열 Secret 하나만 읽을 수 있다(그 Secret에만).
resource "google_secret_manager_secret_iam_member" "logging_server_database_url" {
  project   = var.project_id
  secret_id = google_secret_manager_secret.logging_api_database_url.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.logging_server.email}"
}

# Secret 껍데기 3개. replication은 gcloud로 처음 만들 때의 기본값(automatic)과 같게 둔다.
# replication이 다르면 Terraform이 교체(삭제 후 생성)하려 하고, 그러면 넣어 둔 값이 사라진다. plan에 replace가 보이면 멈춘다.
# 지우면 값도 함께 사라지므로 destroy를 막는다.
resource "google_secret_manager_secret" "logging_api_database_url" {
  project   = var.project_id
  secret_id = "logging-api-database-url"
  replication {
    auto {}
  }
  lifecycle {
    prevent_destroy = true
  }
}

# DB 계정 logging_api(로깅 서버)의 비밀번호.
resource "google_secret_manager_secret" "logging_api_db_password" {
  project   = var.project_id
  secret_id = "logging-api-db-password"
  replication {
    auto {}
  }
  lifecycle {
    prevent_destroy = true
  }
}

# DB 계정 logging_airflow(Airflow 내보내기 DAG)의 비밀번호.
resource "google_secret_manager_secret" "logging_airflow_db_password" {
  project   = var.project_id
  secret_id = "logging-airflow-db-password"
  replication {
    auto {}
  }
  lifecycle {
    prevent_destroy = true
  }
}
