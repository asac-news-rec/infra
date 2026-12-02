# Cloud SQL Auth Proxy용 GCP 서비스 계정.
# 프록시 파드(airflow/cloud-sql-proxy)가 Workload Identity로 이 계정을 쓰고, 이 계정이 Cloud SQL에 접속할 자격(roles/cloudsql.client)을 가진다.
# DB 계정과 비밀번호는 여기서 만들지 않는다(README-platform.md 참고).

resource "google_service_account" "cloudsql_proxy" {
  project      = var.project_id
  account_id   = "cloudsql-proxy"
  display_name = "Cloud SQL Auth Proxy"
}

# 범위: 프로젝트 수준이라 이 프로젝트의 모든 Cloud SQL 인스턴스에 접속 자격이 생긴다. 지금 인스턴스는 news-rec-pg 하나뿐이다.
# 인스턴스를 하나라도 추가하면 이 바인딩을 다시 검토한다(인스턴스 한정 IAM Condition으로 바꾸기). Cloud SQL은 인스턴스 단위 IAM이 없다.
resource "google_project_iam_member" "cloudsql_proxy_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${google_service_account.cloudsql_proxy.email}"
}

resource "google_service_account_iam_member" "cloudsql_proxy_wif" {
  service_account_id = google_service_account.cloudsql_proxy.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[airflow/cloud-sql-proxy]"
}

output "cloudsql_proxy_service_account" {
  value = google_service_account.cloudsql_proxy.email
}
